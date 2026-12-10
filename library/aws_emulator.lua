---@meta aws_emulator
--- prova-aws-emulator: AWS Emulator in a container, for the length of a scope. Editor-only type
--- stub for `require("aws_emulator")`; keep it in sync with init.lua's public API.

---@class aws_emulator.Request
---@field version? string        emulator version, MAJOR.MINOR.PATCH (default: aws_emulator.version)
---@field account_name? string   the name `account get-account-information` answers

---@class aws_emulator.RunOpts
---@field timeout? string        default "120s"

---@class aws_emulator.Emulator
---@field url string                 https://127.0.0.1:<port>
---@field host string                127.0.0.1
---@field port integer               the same number inside and outside the container
---@field container prova.Container  the docker handle
---@field version string             the emulator version running
---@field region string              us-east-1
---@field account string             000000000000
---@field access_key_id string       this run's key id
---@field secret_access_key string   this run's secret
---@field ca_file string             the emulator's certificate (PEM), in `dir`
---@field config_file string         an AWS config file for this run, in `dir`
---@field credentials_file string    an AWS shared credentials file for this run, in `dir`
---@field dir string                 the scope's directory holding those files
---@field env table<string,string>   environment that sends the AWS CLI and SDKs here, overriding real credentials
local Emulator = {}

--- Run the AWS CLI against this emulator, with env and the caller's HOME and PATH; returns trimmed
--- stdout and raises on a non-zero exit.
---@param args string[]
---@param opts? aws_emulator.RunOpts
---@return string
function Emulator:aws(args, opts) end

local aws_emulator = { topologies = {} }

--- The emulator version `container` runs unless a request names another.
---@type string
aws_emulator.version = ""

--- The sha256 of AWS's package for each version `image` will build, by architecture. A version
--- missing here is refused.
---@type table<string, { x86_64: string, aarch64: string }>
aws_emulator.checksums = {}

--- Build the emulator image for `version` and the Docker host's architecture, after checking the
--- package's pinned sha256 and AWS's signature, or reuse one already tagged
--- `prova-aws-emulator:<version>-<arch>-<recipe>`. Returns the tag.
---@param version? string
---@return string
function aws_emulator.image(version) end

--- Run the emulator for the length of ctx's scope and return once it answers over TLS.
---@param ctx prova.Context
---@param opts? aws_emulator.Request
---@return aws_emulator.Emulator
function aws_emulator.container(ctx, opts) end

aws_emulator.topologies.emulator = aws_emulator.container

return aws_emulator
