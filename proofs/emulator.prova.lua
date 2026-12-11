-- Self-test for prova-aws-emulator: each claim in docs/design/contract.md, proven against a real
-- emulator container, the way a consumer uses it. Needs docker and curl; the proofs that drive the
-- AWS CLI also need aws. Each skips cleanly where its tools are absent.

local emulator = require("aws_emulator")
local C = "docs/design/contract.md#"
local BASE = { "docker", "curl" }
local CLI = { "docker", "curl", "aws" }
local OTHER_VERSION = "1.0.1170"

local shared = prova.fixture("emulator", Scope.File, function(ctx)
	return emulator.container(ctx, { account_name = "prova-emulator" })
end)

local function curl_sts(r, secret)
	return shell.run({
		"curl", "-sS", "--fail-with-body", "--cacert", r.ca_file,
		"--aws-sigv4", "aws:amz:" .. r.region .. ":sts",
		"--user", r.access_key_id .. ":" .. (secret or r.secret_access_key),
		"--data", "Action=GetCallerIdentity&Version=2011-06-15",
		r.url .. "/",
	}, { timeout = "30s" })
end

local function inspect(ref, format)
	return (shell.run({ "docker", "image", "inspect", "-f", format, ref }, { timeout = "30s", check = true }).stdout:gsub("%s+$", ""))
end

prova.test("the namespace carries container, image, version, checksums and the emulator topology", { covers = C .. "namespace" }, function(t)
	t:expect(type(emulator.container)):equals("function")
	t:expect(type(emulator.image)):equals("function")
	t:expect(emulator.version):matches("^%d+%.%d+%.%d+$")
	t:expect(emulator.checksums[emulator.version].x86_64):matches("^%x+$")
	t:expect(emulator.checksums[emulator.version].aarch64):matches("^%x+$")
	t:expect(rawequal(emulator.topologies.emulator, emulator.container), "topologies.emulator is container"):is_true()
end)

prova.test("the container runs the pinned version", { requires = BASE, timeout = "600s", covers = C .. "pinned-version" }, function(t)
	local r = t:use(shared)
	t:expect(r.version):equals(emulator.version)
	t:expect(r.container:run({ "aws-emulator", "-v" })):contains("Version: " .. emulator.version)
end)

prova.test("a request can name another version", { requires = BASE, timeout = "600s", covers = C .. "pinned-version" }, function(t)
	local r = emulator.container(t, { version = OTHER_VERSION })
	t:expect(r.version):equals(OTHER_VERSION)
	t:expect(r.container:run({ "aws-emulator", "-v" })):contains("Version: " .. OTHER_VERSION)
end)

prova.test("the image is built for this host, tagged by version, arch and recipe, and reused", { requires = BASE, timeout = "600s", covers = C .. "built-locally" }, function(t)
	local arch = (shell.run({ "docker", "version", "-f", "{{.Server.Arch}}" }, { timeout = "30s", check = true }).stdout:gsub("%s+$", ""))
	local tag = emulator.image()
	local recipe = tag:match("^prova%-aws%-emulator:" .. emulator.version:gsub("%.", "%%.") .. "%-" .. arch .. "%-(%x+)$")
	t:expect(recipe, "tag " .. tag):never():is_nil()
	t:expect(#recipe, "recipe hash length"):equals(12)
	local id = inspect(tag, "{{.Id}}")
	t:expect(inspect(tag, "{{.Architecture}}")):equals(arch)
	t:expect(emulator.image()):equals(tag)
	t:expect(inspect(tag, "{{.Id}}"), "image id after a second call"):equals(id)
	t:expect(emulator.image(OTHER_VERSION), "another version's tag"):never():equals(tag)
end)

prova.test("a version with no pinned checksum is refused before anything is built", { covers = C .. "verified-package" }, function(t)
	local ok, err = pcall(emulator.image, "1.0.1")
	t:expect(ok):is_false()
	t:expect(tostring(err)):contains("no pinned sha256 for version 1.0.1")
end)

prova.test("a package whose sha256 is not the pinned one fails the build", { requires = BASE, timeout = "600s", covers = C .. "verified-package" }, function(t)
	local pinned = emulator.checksums[emulator.version]
	t:defer(function() emulator.checksums[emulator.version] = pinned end)
	emulator.checksums[emulator.version] = { x86_64 = string.rep("0", 64), aarch64 = string.rep("0", 64) }
	local ok, err = pcall(emulator.image)
	t:expect(ok):is_false()
	t:expect(tostring(err)):contains("sha256 is not the pinned one")
end)

prova.test("telemetry is off", { requires = BASE, timeout = "600s", covers = C .. "telemetry-off" }, function(t)
	t:expect(t:use(shared).container:logs()):contains("telemetry: disabled")
end)

prova.test("the port is published on loopback only, at the emulator's own number", { requires = BASE, timeout = "600s", covers = C .. "loopback-only" }, function(t)
	local r = t:use(shared)
	t:expect(r.url):equals("https://127.0.0.1:" .. r.port)
	t:expect(r.container:host_port(r.port)):equals(r.port)
	local published = shell.run({ "docker", "port", r.container.id }, { timeout = "30s", check = true }).stdout
	for line in published:gmatch("[^\n]+") do
		t:expect(line, "published port"):equals(r.port .. "/tcp -> 127.0.0.1:" .. r.port)
	end
	t:expect(r.container:logs()):contains('"endpoint_url":"' .. r.url .. '"')
end)

prova.test("it answers its health route as soon as container returns", { requires = BASE, timeout = "600s", covers = C .. "ready-when-returned" }, function(t)
	local r = emulator.container(t)
	local health = shell.run({ "curl", "-sS", "--fail", "--cacert", r.ca_file, r.url .. "/__admin/health" }, { timeout = "30s" })
	t:expect(health.code):equals(0)
	t:expect(health.stdout):equals("ok")
end)

prova.test("a request signed with the run's keys is answered as account 000000000000", { requires = BASE, timeout = "600s", covers = C .. "signed-access" }, function(t)
	local r = t:use(shared)
	t:expect(r.account):equals("000000000000")
	local ok = curl_sts(r)
	t:expect(ok.code, ok.stdout .. ok.stderr):equals(0)
	t:expect(ok.stdout):contains("<Account>000000000000</Account>")
	local bad = curl_sts(r, string.rep("0", 40))
	t:expect(bad.code, "a wrong secret"):never():equals(0)
end)

prova.test("env reaches the emulator even over a caller's real-looking credentials", { requires = CLI, timeout = "600s", covers = C .. "env" }, function(t)
	local r = t:use(shared)
	for _, k in ipairs({ "AWS_ENDPOINT_URL", "AWS_CA_BUNDLE", "AWS_CONFIG_FILE", "AWS_SHARED_CREDENTIALS_FILE",
		"AWS_REGION", "AWS_PROFILE", "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN" }) do
		t:expect(r.env[k], k):never():is_nil()
	end
	-- `env` applies its assignments in order, so the caller's variables come first and r.env after:
	-- the same layering as a process that inherits a real session and is handed r.env.
	local argv = { "env", "AWS_PROFILE=not-a-profile-here", "AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE",
		"AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "AWS_SESSION_TOKEN=a-real-session-token" }
	for k, v in pairs(r.env) do argv[#argv + 1] = k .. "=" .. v end
	for _, a in ipairs({ "aws", "sts", "get-caller-identity", "--query", "Account", "--output", "text" }) do argv[#argv + 1] = a end
	local who = shell.run(argv, { timeout = "60s" })
	t:expect(who.code, who.stdout .. who.stderr):equals(0)
	t:expect((who.stdout:gsub("%s+$", ""))):equals("000000000000")
	t:expect(r:aws({ "sts", "get-caller-identity", "--query", "Account", "--output", "text" })):equals("000000000000")
	t:expect(r.env.AWS_IGNORE_CONFIGURED_ENDPOINT_URLS):equals("false")
end)

-- A prova whose own environment points a service elsewhere, or tells the CLI to ignore configured
-- endpoints, as a caller's shell might. The service endpoint is a closed loopback port, so a
-- regression fails here without a request leaving the machine.
local NESTED = [[
local e = require("aws_emulator").container(ctx)
return { account = e:aws({ "sts", "get-caller-identity", "--query", "Account", "--output", "text" }),
  sts = e.env.AWS_ENDPOINT_URL_STS, url = e.url }
]]

local function nested(t, env)
	local base = { AWS_ACCESS_KEY_ID = "AKIAIOSFODNN7EXAMPLE", AWS_SECRET_ACCESS_KEY = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY" }
	for k, v in pairs(env) do base[k] = v end
	local res = shell.run({ prova.bin, "eval", "-" }, { cwd = prova.root, stdin = NESTED, env = base, timeout = "300s" })
	t:expect(res.code, res.stdout .. res.stderr):equals(0)
	local ok, out = pcall(json.decode, res.stdout)
	t:expect(ok, "nested output is JSON: " .. res.stdout):is_true()
	return out
end

prova.test("env holds over a caller's service endpoint and its ignore-endpoints flag", { requires = CLI, timeout = "600s", covers = C .. "env" }, function(t)
	local sts = nested(t, { AWS_ENDPOINT_URL_STS = "https://127.0.0.1:9" })
	t:expect(sts.account, "with AWS_ENDPOINT_URL_STS set"):equals("000000000000")
	t:expect(sts.sts):equals(sts.url)
	local ignored = nested(t, { AWS_IGNORE_CONFIGURED_ENDPOINT_URLS = "true" })
	t:expect(ignored.account, "with AWS_IGNORE_CONFIGURED_ENDPOINT_URLS=true"):equals("000000000000")
end)

prova.test("a request can name the account", { requires = CLI, timeout = "600s", covers = C .. "account-name" }, function(t)
	local r = t:use(shared)
	t:expect(r:aws({ "account", "get-account-information", "--query", "AccountName", "--output", "text" })):equals("prova-emulator")
end)

prova.test("the files live in the scope's directory", { requires = BASE, timeout = "600s", covers = C .. "hermetic" }, function(t)
	local r = t:use(shared)
	for _, f in ipairs({ r.ca_file, r.config_file, r.credentials_file }) do
		t:expect(fs.exists(f), f):is_true()
		t:expect(f:sub(1, #r.dir + 1), f):equals(r.dir .. "/")
	end
end)

-- The environment for a prova with a HOME of its own: the same Docker as this one (its config,
-- host and context), so a context-only setup such as colima still reaches the daemon.
local DOCKER_VARS = { "DOCKER_HOST", "DOCKER_CONTEXT", "DOCKER_CERT_PATH", "DOCKER_TLS_VERIFY" }

local function isolated(home, extra)
	local env = { HOME = home, DOCKER_CONFIG = os.getenv("DOCKER_CONFIG") or ((os.getenv("HOME") or "") .. "/.docker") }
	for _, k in ipairs(DOCKER_VARS) do env[k] = os.getenv(k) end
	for k, v in pairs(extra or {}) do env[k] = v end
	return env
end

local function eval_in(t, env, snippet)
	local res = shell.run({ prova.bin, "eval", "-" }, { cwd = prova.root, timeout = "300s", env = env, stdin = snippet })
	t:expect(res.code, res.stdout .. res.stderr):equals(0)
	local ok, out = pcall(json.decode, res.stdout)
	t:expect(ok, "nested output is JSON: " .. res.stdout):is_true()
	return out
end

-- A prova with a HOME of its own, so the check sees only what this package does: other processes
-- on the machine may be using the real ~/.aws.
prova.test("a run leaves its caller's ~/.aws untouched, from start to teardown", { requires = CLI, timeout = "600s", covers = C .. "hermetic" }, function(t)
	local home = t:tempdir("home")
	local env = isolated(home)
	local seen = eval_in(t, env, [[
local e = require("aws_emulator").container(ctx)
e:aws({ "sts", "get-caller-identity" })
e:aws({ "s3api", "list-buckets" })
return { docker_config = os.getenv("DOCKER_CONFIG"), docker_host = os.getenv("DOCKER_HOST") or "",
  docker_context = os.getenv("DOCKER_CONTEXT") or "" }
]])
	local docker_config = os.getenv("DOCKER_CONFIG") or ((os.getenv("HOME") or "") .. "/.docker")
	t:expect(seen.docker_config, "the nested run's DOCKER_CONFIG"):equals(docker_config)
	t:expect(seen.docker_host, "the nested run's DOCKER_HOST"):equals(os.getenv("DOCKER_HOST") or "")
	t:expect(seen.docker_context, "the nested run's DOCKER_CONTEXT"):equals(os.getenv("DOCKER_CONTEXT") or "")
	t:expect(fs.exists(home .. "/.aws"), "~/.aws after the emulator ran and stopped"):is_false()
end)

-- The shape of an asdf, mise or pyenv shim: the aws on PATH resolves the real CLI through $HOME.
prova.test("aws() works with a CLI found through a HOME-relative shim", { requires = CLI, timeout = "600s", covers = C .. "caller-home" }, function(t)
	local home = t:tempdir("home")
	local real = (shell.run({ "sh", "-c", "command -v aws" }, { timeout = "10s", check = true }).stdout:gsub("%s+$", ""))
	fs.mkdir(home .. "/.tools/aws/bin")
	fs.mkdir(home .. "/.shims")
	shell.run({ "ln", "-s", real, home .. "/.tools/aws/bin/aws" }, { timeout = "10s", check = true })
	fs.write(home .. "/.shims/aws", '#!/bin/sh\n: > "$HOME/.shim-used"\nexec "$HOME/.tools/aws/bin/aws" "$@"\n')
	shell.run({ "chmod", "+x", home .. "/.shims/aws" }, { timeout = "10s", check = true })
	local out = eval_in(t, isolated(home, { PATH = home .. "/.shims:" .. (os.getenv("PATH") or "") }), [[
local e = require("aws_emulator").container(ctx)
return { account = e:aws({ "sts", "get-caller-identity", "--query", "Account", "--output", "text" }) }
]])
	t:expect(out.account):equals("000000000000")
	t:expect(fs.exists(home .. "/.shim-used"), "the shim ran"):is_true()
end)

-- AWS CLI 2.36.14 and later keep a session database under $HOME/.aws/cli/cache on every call. The
-- pinned Linux CLI, with no network and a closed loopback endpoint, shows env's setting stops it:
-- the control run without it writes the database.
local CLI_IMAGE = "public.ecr.aws/aws-cli/aws-cli:2.43.6@sha256:79f6b42c51f4a3666db5f387a68c997e68910d2f1224183381cf6f39e947bbb9"

local function cli_writes(extra)
	local argv = { "docker", "run", "--rm", "--network", "none", "--entrypoint", "sh",
		"-e", "AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE", "-e", "AWS_SECRET_ACCESS_KEY=dummy",
		"-e", "AWS_REGION=us-east-1", "-e", "AWS_ENDPOINT_URL=https://127.0.0.1:9", "-e", "AWS_MAX_ATTEMPTS=1" }
	for k, v in pairs(extra) do
		argv[#argv + 1] = "-e"
		argv[#argv + 1] = k .. "=" .. v
	end
	argv[#argv + 1] = CLI_IMAGE
	argv[#argv + 1] = "-c"
	argv[#argv + 1] = 'H=$(mktemp -d); HOME=$H aws sts get-caller-identity --cli-connect-timeout 2 >/dev/null 2>&1; find "$H" -type f | sed "s|^$H|~|"'
	return (shell.run(argv, { timeout = "300s", check = true }).stdout:gsub("%s+$", ""))
end

prova.test("env keeps the AWS CLI from writing its session database", { requires = BASE, timeout = "600s", covers = { C .. "env", C .. "hermetic" } }, function(t)
	local r = t:use(shared)
	t:expect(cli_writes({}), "the CLI on its own"):equals("~/.aws/cli/cache/session.db")
	local cli = {}
	for k, v in pairs(r.env) do
		if k:match("^AWS_CLI_") then cli[k] = v end
	end
	t:expect(cli_writes(cli), "the CLI with env's AWS_CLI_ settings"):equals("")
end)

local gone = prova.fixture("gone", Scope.File, function() return {} end)

local held = prova.test("an emulator held by a test", { requires = BASE, timeout = "600s", covers = C .. "teardown" }, function(t)
	local r = emulator.container(t)
	t:use(gone).id, t:use(gone).dir = r.container.id, r.dir
	t:expect(fs.exists(r.ca_file), "ca_file while held"):is_true()
end)

prova.test("is removed, with its files, when the test ends", { requires = BASE, depends_on = { held }, timeout = "60s", covers = C .. "teardown" }, function(t)
	local g = t:use(gone)
	local listed = shell.run({ "docker", "ps", "-aq", "--no-trunc", "--filter", "id=" .. g.id }, { timeout = "30s", check = true })
	t:expect((listed.stdout:gsub("%s+", ""))):equals("")
	t:expect(fs.exists(g.dir), g.dir):is_false()
end)

prova.test("the AWS CLI round-trips an object through S3", { requires = CLI, timeout = "600s", covers = C .. "serves-aws" }, function(t)
	local r = t:use(shared)
	local dir = t:tempdir("s3")
	local body = "prova was here\nline two\n"
	fs.write(dir .. "/in.txt", body)
	r:aws({ "s3api", "create-bucket", "--bucket", "prova-proof" })
	r:aws({ "s3api", "put-object", "--bucket", "prova-proof", "--key", "dir/in.txt", "--body", dir .. "/in.txt" })
	r:aws({ "s3api", "get-object", "--bucket", "prova-proof", "--key", "dir/in.txt", dir .. "/out.txt" })
	t:expect(fs.read(dir .. "/out.txt")):equals(body)
end)
