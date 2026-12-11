# prova-aws-emulator

A package for [Prova](https://github.com/prova-rs/prova): [AWS Emulator](https://github.com/aws/aws-emulator)
as a **topology**. It's a local stand-in for the AWS APIs, with no AWS account and no network, so you
can black-box test software that calls S3, SQS, DynamoDB, STS and the rest.

In Prova a **package** is one `prova.toml`-rooted unit that exports a namespace and runs its own
proofs. The factory lives in `init.lua`, its proofs in `proofs/`. It runs the emulator with Docker
and reaches it with `curl` and the AWS CLI, through `shell.run`.

## Use it

Declare it in your project's `prova.toml` (prova 0.30.18 or later) and register the topology:

```toml
[dependencies]
aws_emulator = { git = "https://github.com/prova-rs/prova-aws-emulator", tag = "v1" }

[topologies]
aws = { package = "aws_emulator", topology = "emulator" }
```

Then `prova up aws` holds an emulator until Ctrl-C and prints its endpoint. `prova start aws` holds
one in the background, and the whole resource, `env` included, is in
`.prova/var/running/aws.json` under `value`. In a test, use the factory directly:

```lua
local emulator = require("aws_emulator")

local aws = prova.fixture("aws", Scope.File, function(ctx)
  return emulator.container(ctx)
end)

prova.test("the app writes its report to S3", { requires = { "docker", "curl", "aws" } }, function(t)
  local e = t:use(aws)
  e:aws({ "s3api", "create-bucket", "--bucket", "reports" })
  shell.run({ "./my-app", "publish" }, { env = e.env, check = true })   -- the app reaches the emulator
  t:expect(e:aws({ "s3api", "list-objects-v2", "--bucket", "reports", "--query", "KeyCount" })):equals("1")
end)
```

## API

- `emulator.container(ctx, { version?, account_name? })` runs the emulator for the length of ctx's
  scope and returns once it answers over TLS. The resource carries `url`, `port`, `container`,
  `version`, `region` (`us-east-1`), `account` (`000000000000`), `access_key_id`,
  `secret_access_key`, `ca_file`, `config_file`, `credentials_file`, `env`, and
  `aws(args, { timeout? })`, which runs the AWS CLI against it.
- `env` sends the AWS CLI and the AWS SDKs that read `AWS_ENDPOINT_URL` to the emulator. Pass it to
  `shell.run` or `shell.spawn`. It overrides `AWS_PROFILE`, the access keys and `AWS_SESSION_TOKEN`,
  sets `AWS_IGNORE_CONFIGURED_ENDPOINT_URLS=false`, and points any `AWS_ENDPOINT_URL_<SERVICE>` in
  prova's environment at the emulator, so a process given `env` can't fall back to a real session
  or endpoint. An older SDK that ignores `AWS_ENDPOINT_URL` needs the endpoint set in its code. It sets `AWS_CA_BUNDLE` (AWS CLI, Python, Go) and
  `NODE_EXTRA_CA_CERTS` (Node.js). The Rust and .NET SDKs read `SSL_CERT_FILE` instead. Set that to
  `ca_file` yourself, because it replaces the process's whole trust store.
- `account_name` sets the name `account get-account-information` answers. That helps code that
  checks which account it's in.
- `emulator.image(version?)` builds the image, or reuses it, and returns its tag. Call it in a setup
  step to pay for the build up front.
- `emulator.version` is the pinned emulator version, and `emulator.checksums` holds the pinned
  sha256 of AWS's package for each version it will build.

## The image

AWS publishes no image, so the package builds one from AWS's own package for the pinned version and
your machine's architecture, on an Amazon Linux base image pinned by digest. Before installing the
package, the build checks its sha256 against `checksums` and AWS's signature against AWS's
publishing key, and fails on either mismatch. The image is tagged
`prova-aws-emulator:<version>-<arch>-<recipe>`, where `<recipe>` hashes the Dockerfile, the key and
the checksums, so a changed recipe builds a new image. The first build takes about a
minute and the image is about 2.2 GB. Later runs reuse it, and an emulator starts in about a second.

The version is pinned because AWS ships several releases a day, and a patch release can change what
a service answers. To move to a newer version, verify its package as AWS's user guide describes
(`gpg --verify` against the key with fingerprint `98BC F336 A3BE 53B7 34E9 67C5 2E5B F49B D940
F624`), add its sha256 for both architectures to `checksums`, change `version`, run the proofs, and
release.

## What it is, and what it isn't

- It serves the AWS APIs, as one account (`000000000000`) in one region. It doesn't evaluate IAM
  policies, and its fidelity varies by service. AWS publishes the scores with each release. A proof
  that passes against it doesn't prove how real AWS behaves; for that, also prove it against a real
  account.
- Telemetry is turned off.
- The port is published on `127.0.0.1` only, at the same number inside and outside the container.
- The emulator's certificate names `localhost`, `127.0.0.1` and `::1`, so reach it from the host. A
  container on a topology network can't verify it.
- The emulator reports some resource addresses, such as an EC2 instance's public IP, as real AWS
  addresses. Don't connect to them.
- Docker Desktop's default memory is enough. AWS suggests capping the emulator at 2 GiB.
- Nothing is written to your `~/.aws`. Its keys, certificate and config live in the scope's
  directory and go away with it. `env` sets `AWS_CLI_SESSION_ID_DISABLED=true`, so AWS CLI 2.36.14
  and later, run by `aws()` or by your own process, keep no session database in
  `~/.aws/cli/cache`. An older CLI ignores the setting and may write it.
- `aws()` runs the CLI with your `HOME` and `PATH`, so a CLI installed through asdf, mise, pyenv or
  `pip --user` works.

## Requirements

Docker and `curl`. The AWS CLI is needed only for `aws()` and the proofs that use it. Gate tests with
`requires = { "docker", "curl" }` (add `"aws"` if they use the CLI), so they skip where those are
absent.

## Design

The package's contract lives in [`docs/design/contract.md`](docs/design/contract.md), declared as
Prova's spec source in `prova.toml`. Each normative statement there carries a `<!-- claim: id -->`
anchor, and each proof in `proofs/` names the claims it proves with `covers`.

## Develop

```bash
prova                        # run proofs/ (builds two emulator versions the first time)
prova package lint init.lua  # check the namespacing grammar
prova attest                 # every claim proven
prova specs backfill         # every proof backed by a claim
```

When you change the API, update the contract first, then the proof that covers the claim, then the
code.

The **Test** workflow runs the self-test on every push. The **Release** workflow (dispatched
manually) tags the next version, so consumers can pin `prova-rs/prova-aws-emulator@vX.Y.Z`.

MIT licensed.
