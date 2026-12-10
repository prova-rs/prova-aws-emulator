-- prova-aws-emulator: AWS Emulator (github.com/aws/aws-emulator) in a container, for the length of a
-- scope. docs/design/contract.md is the spec; each claim is proven in proofs/.
--
--   local emulator = require("aws_emulator")
--   local aws = emulator.container(ctx)                 -- built once per version, then ~1s to start
--   aws:aws({ "s3api", "create-bucket", "--bucket", "b" })
--   shell.run({ "my-app" }, { env = aws.env })          -- the app reaches the emulator, never AWS
--
-- AWS publishes no image, so `image` builds one from AWS's package for the pinned version. The
-- emulator writes its keys and certificate inside the container; they are copied into the scope's
-- directory, never the caller's ~/.aws. The port is the same number inside and outside the container,
-- because the emulator puts it in the URLs it returns.

local M = { topologies = {} }

--- The emulator version `container` runs unless a request names another.
M.version = "1.0.1172"

local REGION = "us-east-1"
local ACCOUNT = "000000000000"
local HOME = "/home/emulator"
local REQUEST_KEYS = { version = true, account_name = true }

-- Installs AWS's package for VERSION and the build's architecture: AWS's own Dockerfile, with the
-- version pinned instead of LTS/latest.
local DOCKERFILE = [[
FROM public.ecr.aws/amazonlinux/amazonlinux:2023-minimal
ARG VERSION
ARG TARGETARCH
RUN case "$TARGETARCH" in amd64) a=x86_64 ;; arm64) a=aarch64 ;; *) echo "unsupported architecture: $TARGETARCH" >&2; exit 1 ;; esac \
 && curl -fsSL -o /tmp/aws-emulator.rpm "https://downloads.aws.com/aws-emulator/packages/aws-emulator/LTS/aws-emulator-${VERSION}-1-${a}.rpm" \
 && rpm -i /tmp/aws-emulator.rpm && rm /tmp/aws-emulator.rpm \
 && mkdir -p /home/emulator && chown 1000 /home/emulator
USER 1000
ENV HOME=/home/emulator EMULATOR_BIND_ADDRESS=0.0.0.0
ENTRYPOINT ["aws-emulator"]
]]

local function trim(s)
	return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function json_string(s)
	return '"' .. s:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
end

--- Build the emulator image for `version` (default `M.version`) and the host's architecture, or
--- reuse one already tagged. Returns the tag.
function M.image(version)
	version = version or M.version
	if not tostring(version):match("^%d+%.%d+%.%d+$") then
		error("aws_emulator: version is MAJOR.MINOR.PATCH, like " .. M.version .. "; got " .. tostring(version), 0)
	end
	local tag = "prova-aws-emulator:" .. version
	if shell.run({ "docker", "image", "inspect", tag }, { timeout = "30s" }):ok() then
		return tag
	end
	local dir = fs.tempdir()
	fs.write(dir .. "/Dockerfile", DOCKERFILE)
	return docker.build({ context = dir, tag = tag, buildargs = { VERSION = version } })
end

-- Start the container on a free port, publishing it at the same number. A port taken between
-- choosing it and binding it is retried with another.
local function start(image)
	local last
	for _ = 1, 3 do
		local port = net.free_port()
		local ok, c = pcall(docker.run, {
			image = image,
			command = { "--port", tostring(port), "--telemetry", "off" },
			ports = { { container = port, host = port } },
			wait = { log = "emulator server information", timeout = "60s" },
		})
		if ok then return c, port end
		last = c
		if not tostring(c):lower():find("already", 1, true) then break end
	end
	error("aws_emulator: the emulator did not start: " .. tostring(last), 0)
end

local function credentials(text)
	local id = text:match("aws_access_key_id%s*=%s*(%S+)")
	local secret = text:match("aws_secret_access_key%s*=%s*(%S+)")
	if not id or not secret then error("aws_emulator: the emulator wrote no credentials", 0) end
	return id, secret
end

--- Run the emulator for the length of ctx's scope. Returns the resource: `url`, `host`, `port`,
--- `container`, `version`, `region`, `account`, `access_key_id`, `secret_access_key`, `ca_file`,
--- `config_file`, `credentials_file`, `dir`, `env`, and `aws(args, { timeout? })`.
---@param ctx prova.Context
---@param opts? { version?: string, account_name?: string }
function M.container(ctx, opts)
	opts = opts or {}
	for k in pairs(opts) do
		if not REQUEST_KEYS[k] then error("aws_emulator: " .. tostring(k) .. " is not a request option", 0) end
	end
	local version = opts.version or M.version
	local c, port = start(M.image(version))
	ctx:manage(c)

	local inside = HOME .. "/.aws/emulator/" .. port
	local dir = ctx:tempdir("aws_emulator")
	local url = "https://127.0.0.1:" .. port
	local r = {
		url = url, host = "127.0.0.1", port = port, container = c, version = version,
		region = REGION, account = ACCOUNT, dir = dir,
		ca_file = dir .. "/ca.pem", config_file = dir .. "/config", credentials_file = dir .. "/credentials",
	}
	fs.write(r.ca_file, c:run({ "cat", inside .. "/ca.pem" }))
	r.access_key_id, r.secret_access_key = credentials(c:run({ "cat", inside .. "/emulator_credentials" }))
	fs.write(r.credentials_file, string.format("[default]\naws_access_key_id = %s\naws_secret_access_key = %s\n",
		r.access_key_id, r.secret_access_key))
	fs.write(r.config_file, string.format(
		"[default]\nregion = %s\nendpoint_url = %s\nca_bundle = %s\ns3 =\n  signature_version = s3v4\n",
		REGION, url, r.ca_file))

	r.env = {
		AWS_ENDPOINT_URL = url,
		AWS_CA_BUNDLE = r.ca_file,
		NODE_EXTRA_CA_CERTS = r.ca_file,
		AWS_CONFIG_FILE = r.config_file,
		AWS_SHARED_CREDENTIALS_FILE = r.credentials_file,
		AWS_PROFILE = "default",
		AWS_DEFAULT_PROFILE = "default",
		AWS_ACCESS_KEY_ID = r.access_key_id,
		AWS_SECRET_ACCESS_KEY = r.secret_access_key,
		AWS_SESSION_TOKEN = "",
		AWS_SECURITY_TOKEN = "",
		AWS_REGION = REGION,
		AWS_DEFAULT_REGION = REGION,
		AWS_EC2_METADATA_DISABLED = "true",
		AWS_DISABLE_HOST_PREFIX_INJECTION = "true",
		AWS_PAGER = "",
	}

	-- Ready is the health route answering over TLS with this run's certificate, not the log line.
	prova.retry(function()
		local h = shell.run({ "curl", "-sS", "--fail", "--cacert", r.ca_file, url .. "/__admin/health" }, { timeout = "10s" })
		return h:ok() and trim(h.stdout) == "ok"
	end, { timeout = "60s", every = "250ms", message = "the emulator never answered its health route at " .. url })

	--- Run the AWS CLI against this emulator; returns trimmed stdout and raises on a non-zero exit.
	function r:aws(args, run_opts)
		local argv = { "aws" }
		for _, a in ipairs(args) do argv[#argv + 1] = a end
		local res = shell.run(argv, { env = self.env, timeout = (run_opts or {}).timeout or "120s" })
		if not res:ok() then
			error("aws " .. table.concat(args, " ") .. " failed:\n" .. trim(res.stdout .. res.stderr), 0)
		end
		return trim(res.stdout)
	end

	if opts.account_name then
		local put = shell.run({
			"curl", "-sS", "--fail-with-body", "--cacert", r.ca_file,
			"--aws-sigv4", "aws:amz:" .. REGION .. ":account",
			"--user", r.access_key_id .. ":" .. r.secret_access_key,
			"-H", "Content-Type: application/json",
			"--data", "{\"AccountName\":" .. json_string(opts.account_name) .. "}",
			url .. "/putAccountName",
		}, { timeout = "30s" })
		if not put:ok() then
			error("aws_emulator: naming the account failed:\n" .. trim(put.stdout .. put.stderr), 0)
		end
	end

	return r
end

M.topologies.emulator = M.container

return M
