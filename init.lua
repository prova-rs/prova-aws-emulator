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

--- The sha256 of AWS's package for each version this package will build, by architecture. A version
--- missing here is refused; add one after checking its AWS signature.
M.checksums = {
	["1.0.1172"] = {
		x86_64 = "8dbd7a6f9d9f31b10c6817d0158700cda1234b71cc83627a3e4a16d3c66ee4cd",
		aarch64 = "ed7992186702486f4cf1465f9b55698a9aa9c0c66c922b254150d19267b7e4fb",
	},
	["1.0.1170"] = {
		x86_64 = "065e3334fd98214ee8217a4200193024fbec8a47f2e0ae8e59f187aeff34c50a",
		aarch64 = "6df771771e6b75deab7a19a45fa3d79159a71c1d462f15bf6211cfa332fe4080",
	},
}

local REGION = "us-east-1"
local ACCOUNT = "000000000000"
local HOME = "/home/emulator"
local REQUEST_KEYS = { version = true, account_name = true }

-- AWS's publishing key, from https://downloads.aws.com/keys/gpg/current.asc. The build also checks
-- its fingerprint against the one AWS's user guide states.
local SIGNING_KEY = [[
-----BEGIN PGP PUBLIC KEY BLOCK-----
Comment: 98BC F336 A3BE 53B7 34E9  67C5 2E5B F49B D940 F624
Comment: SSM Publishing <ssm-publishing@amazon.com>

xsFNBGpea24BEACTZvlXnGJPWFzl5HA8leteS+5BRNVRe344uxJj89bdfig8gQLJ
afoiKWZ7x19YT6YUuPowfr8Zc21oUmArZn0y6xqjwSryiVjnqMWUnTHY04pajJSq
bgtrB4SYK3Y1HgCp6xFllnqDKSBqb2qgYC6WMIBiVBkkdiQxORyREnoMQjnjMBj2
TnrXpHS5h4BZdtzj+WyIDHkpmO7Y64hasPZlNEZH0ZLJqyrkZQPdtJBbLC1gxez5
yqiaxWnufYx1pMVLLI7o4kvAwY6B4X4Tdi8ZG+8RKdV7OlApDt7p28USQOQfSJGs
Dx1jXBQ6VF2/3tPJCCnaXDLkJsqUpxU6Txb+Env6IaUcs4nC9DI0amjE/IeEoXS/
+RnNGidyjJkZtGwnksqxNrtznM5VyEF7lSO3FYdlGtchWOdmdcqKvWSsxuX/qb9T
VoI2Jqt3Ezefbr3imK1xOvkIsrXEG4rLmCzo6dUP9jt3uQWsp0OuSb4GPc/TE6cb
d7scnPObhBNUCLYO0Np6O8pgzZcdlpQaGAY5XRG8y0nFYNKD1lqeJwNtRoA8RpZh
I5bcZIRpFXT9fx/wd78O6P3XyFE107lpvBhbPigAkmtzY0YyMeS5T5HocbgAlsy0
IBJUMjFe2JlqF6LpxvyR3UPxgVx6UTxrvtnBRV6+tiAxaa8f1gha+XbFEQARAQAB
zSpTU00gUHVibGlzaGluZyA8c3NtLXB1Ymxpc2hpbmdAYW1hem9uLmNvbT7Cwb4E
EwEKAHIFgmrrUOcJEC5b9JvZQPYkRxQAAAAAAB4AIHNhbHRAbm90YXRpb25zLnNl
cXVvaWEtcGdwLm9yZyvsTXzac/wo+ScPRGt93f4AbTbKGfKLuubkuXd9s3ynApsD
FiEEmLzzNqO+U7c06WfFLlv0m9lA9iQAAILkD/wPYBplNY1Sv9BT/2ABCLLZMVjg
2ywyV5Wja2nR68TdQHvKVLMGxyrQvVHWV7+iybvEyMDkqpLdwl1VWjq6tD6oeepf
ChDYyAFHtVb5vz+8rQ06/erMYrQtVW9b9qtQ9VK0dRRBzj3sLknJBNQZyqSFburL
29BGHneyF1P7S+QiRw9RmQPS05S8Y9j9iAiA/Prmrte3KwJBP6F78Z2dyNGfIQh+
d7HcMMd7XZ0ycOOjx8TB5bzhzRCzyAKZpOSjDnH1zPPDv9sq2vtJigkGj0/m0MYM
C+IqceYr1zYr91AreF7n27d29MMz2l0WF+Pv81EBBultE58dx8lFRQmZ04l19SX4
xsfPAOV15PIxoxX29nBFyt8nqir9byFg/njNV21yD9hGYBXTbve1E/zioL6/7HfV
a/4UJadYUakfFe7Q2MGUIC0a+w7xjj4aeP8dNMXUATiym5hpcKRG1FNv8uoomDHu
963MhCaC2mE/kAEX+6314DYa77lSqckA0B5lqDSYNmd5wgC/hD+1AJGI45Eb/UTU
dzf5VPmjSeT0hyOr1sOT0c2kEHhhq2DiN3ZOji2E8OEVDKg00gPxapwKy+qfm2Ko
H3XZxgxybz7s1txMpc/9Ll1+N7eFNOM4jWPzJ+U8bHFy7dGpR+/SHeO2YWfUqmGs
fd/p4hphN70BiHCoNA==
=sUZh
-----END PGP PUBLIC KEY BLOCK-----
]]
local SIGNING_FINGERPRINT = "98BCF336A3BE53B734E967C52E5BF49BD940F624"

-- AWS's own Dockerfile, with the base image pinned by digest and the package pinned by version,
-- verified by AWS's signature and by its sha256 before it is installed. Every published version stays
-- downloadable under LTS/ (LTS/versions.json lists them).
local DOCKERFILE = [[
FROM public.ecr.aws/amazonlinux/amazonlinux:2023-minimal@sha256:9cddb4769c6ef84fc913e64b14bc1986b92e9bf2854d9bdcd18b6015b2cdf8fb
ARG VERSION
ARG FINGERPRINT
ARG SHA256_X86_64
ARG SHA256_AARCH64
ARG TARGETARCH
COPY aws-publishing.asc /tmp/aws-publishing.asc
RUN set -eu; \
 case "$TARGETARCH" in amd64) a=x86_64; sum="$SHA256_X86_64" ;; arm64) a=aarch64; sum="$SHA256_AARCH64" ;; *) echo "aws_emulator: unsupported architecture: $TARGETARCH" >&2; exit 1 ;; esac; \
 f="aws-emulator-${VERSION}-1-${a}.rpm"; u="https://downloads.aws.com/aws-emulator/packages/aws-emulator/LTS/$f"; \
 curl -fsSL -o "/tmp/$f" "$u"; curl -fsSL -o "/tmp/$f.sig" "$u.sig"; \
 echo "$sum  /tmp/$f" | sha256sum -c --quiet - || { echo "aws_emulator: $f: sha256 is not the pinned one" >&2; exit 1; }; \
 export GNUPGHOME="$(mktemp -d)"; gpg --batch --quiet --no-autostart --import /tmp/aws-publishing.asc; \
 gpg --batch --no-autostart --with-colons --fingerprint | grep -qx "fpr:::::::::${FINGERPRINT}:" || { echo "aws_emulator: the signing key is not AWS's" >&2; exit 1; }; \
 gpg --batch --quiet --no-autostart --verify "/tmp/$f.sig" "/tmp/$f" || { echo "aws_emulator: $f: AWS's signature does not verify" >&2; exit 1; }; \
 rpm -i "/tmp/$f"; rm -rf "/tmp/$f" "/tmp/$f.sig" /tmp/aws-publishing.asc "$GNUPGHOME"; \
 mkdir -p /home/emulator && chown 1000 /home/emulator
USER 1000
ENV HOME=/home/emulator EMULATOR_BIND_ADDRESS=0.0.0.0
ENTRYPOINT ["aws-emulator"]
]]

local function trim(s)
	return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- FNV-1a, 64-bit: a stable cache key for the recipe, not a security check (the build verifies the
-- package itself).
local function fnv1a(text)
	local h = -3750763034362895579 -- 0xcbf29ce484222325
	for i = 1, #text do
		h = (h ~ text:byte(i)) * 1099511628211
	end
	return string.format("%016x", h)
end

local function json_string(s)
	return '"' .. s:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
end

--- Build the emulator image for `version` (default `M.version`) and the Docker host's architecture,
--- or reuse one already tagged. The tag names the version, the architecture and a hash of the recipe
--- (the Dockerfile, the key and the pinned checksums), so a changed recipe builds a new image.
--- Returns the tag.
function M.image(version)
	version = version or M.version
	if not tostring(version):match("^%d+%.%d+%.%d+$") then
		error("aws_emulator: version is MAJOR.MINOR.PATCH, like " .. M.version .. "; got " .. tostring(version), 0)
	end
	local sums = M.checksums[version]
	if type(sums) ~= "table" or not sums.x86_64 or not sums.aarch64 then
		error("aws_emulator: no pinned sha256 for version " .. version .. "; add it to checksums", 0)
	end
	local arch = trim(shell.run({ "docker", "version", "-f", "{{.Server.Arch}}" }, { timeout = "30s", check = true }).stdout)
	local recipe = fnv1a(table.concat({ DOCKERFILE, SIGNING_KEY, version, arch, SIGNING_FINGERPRINT, sums.x86_64, sums.aarch64 }, "\0")):sub(1, 12)
	local tag = string.format("prova-aws-emulator:%s-%s-%s", version, arch, recipe)
	if shell.run({ "docker", "image", "inspect", tag }, { timeout = "30s" }):ok() then
		return tag
	end
	local dir = fs.tempdir()
	fs.write(dir .. "/Dockerfile", DOCKERFILE)
	fs.write(dir .. "/aws-publishing.asc", SIGNING_KEY)
	return docker.build({ context = dir, tag = tag, buildargs = {
		VERSION = version, FINGERPRINT = SIGNING_FINGERPRINT, SHA256_X86_64 = sums.x86_64, SHA256_AARCH64 = sums.aarch64,
	} })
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
		AWS_IGNORE_CONFIGURED_ENDPOINT_URLS = "false",
	}
	-- A service's own endpoint variable beats AWS_ENDPOINT_URL, so any the caller set point here too.
	for line in shell.run({ "env" }, { timeout = "10s" }).stdout:gmatch("[^\n]+") do
		local name = line:match("^(AWS_ENDPOINT_URL_[%w_]+)=")
		if name then r.env[name] = url end
	end

	-- Ready is the health route answering over TLS with this run's certificate, not the log line.
	prova.retry(function()
		local h = shell.run({ "curl", "-sS", "--fail", "--cacert", r.ca_file, url .. "/__admin/health" }, { timeout = "10s" })
		return h:ok() and trim(h.stdout) == "ok"
	end, { timeout = "60s", every = "250ms", message = "the emulator never answered its health route at " .. url })

	--- Run the AWS CLI against this emulator; returns trimmed stdout and raises on a non-zero exit.
	-- The AWS CLI keeps its own cache under $HOME/.aws/cli/cache (2.4x on Linux writes session.db on
	-- every call), so aws() gives it a HOME in the scope's directory. Config and credentials come from
	-- env's files, never from HOME.
	local cli_home = dir .. "/home"
	fs.mkdir(cli_home)
	function r:aws(args, run_opts)
		local argv = { "aws" }
		for _, a in ipairs(args) do argv[#argv + 1] = a end
		local env = { HOME = cli_home }
		for k, v in pairs(self.env) do env[k] = v end
		local res = shell.run(argv, { env = env, timeout = (run_opts or {}).timeout or "120s" })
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
