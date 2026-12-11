# Contract

This document states what `prova-aws-emulator` guarantees to the projects that depend on it. It is
the package's spec.

Each normative statement carries a `<!-- claim: id -->` anchor. A proof in `proofs/` names the claims
it proves with `covers`. `prova attest` fails on a claim that no passing proof covers, and `prova
specs backfill` fails on a proof that no claim backs.

## What it is, and what it is not

[AWS Emulator](https://github.com/aws/aws-emulator) serves the public AWS APIs on one local HTTPS
endpoint, as one account (`000000000000`), with no AWS account and no network. This package runs it
in a container for the length of a scope and hands back everything a client needs to reach it.

The emulator is a stand-in for AWS, not AWS. It doesn't evaluate IAM policies, serves one region and
one account, and its fidelity varies by service (AWS publishes the scores with each release). A
proof that passes against it shows the code sends what AWS accepts and handles what the emulator
answers. A claim about how real AWS behaves still needs a proof against a real account.

Its certificate names `localhost`, `127.0.0.1` and `::1` only, so it is reachable over TLS from the
host, not from another container on a topology network.

Addresses the emulator reports for resources, such as an EC2 instance's public IP, can be real AWS
addresses. Nothing in a proof should connect to them.

## The namespace

<!-- claim: namespace -->
`require("aws_emulator")` returns a table with `container`, `image`, `version` (the default
emulator version) and `checksums` (the pinned package checksums), and the `emulator` topology,
which is `container`.

## The image

<!-- claim: pinned-version -->
The emulator is pinned. `container` runs the version in `version` unless the request names another
with `version`, and the container reports that version.

<!-- claim: built-locally -->
AWS publishes no image, so `image(version?)` builds one from AWS's package for that version and the
Docker host's architecture, on a base image pinned by digest. It tags the image
`prova-aws-emulator:<version>-<arch>-<recipe>`, where `<recipe>` is a hash of the Dockerfile, the
signing key and the pinned checksums, and returns the tag. An image already tagged is reused, not
rebuilt, so a changed recipe builds a new one. `container` calls it.

<!-- claim: verified-package -->
The package is installed only once its sha256 matches the one pinned in `checksums` for its version
and architecture, and gpg reports a valid signature on it (`VALIDSIG`) whose primary key is AWS's
publishing key, by its pinned fingerprint (`98BC F336 A3BE 53B7 34E9 67C5 2E5B F49B D940 F624`).
Either mismatch fails the build. A version with no pinned checksum is refused before anything is
built.

## Running it

<!-- claim: telemetry-off -->
The emulator runs with telemetry turned off.

<!-- claim: loopback-only -->
The emulator's port is published on `127.0.0.1` only, at the same number inside and outside the
container, so the URLs the emulator returns are reachable from the host. `url` is
`https://127.0.0.1:<port>`.

<!-- claim: ready-when-returned -->
`container` returns only once the emulator answers its health route over TLS.

<!-- claim: signed-access -->
The resource carries `access_key_id`, `secret_access_key` and `ca_file` for this run. A request
signed with them and verified against `ca_file` is answered by the emulator, as account
`000000000000`.

<!-- claim: env -->
`env` is a table of environment variables that sends the AWS CLI and the AWS SDKs that read
`AWS_ENDPOINT_URL` to the emulator: the endpoint, the certificate, a config and a credentials file,
the region, and this run's keys. It overrides the variables that could supply real credentials
(`AWS_PROFILE`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`) or send requests
elsewhere: it sets `AWS_IGNORE_CONFIGURED_ENDPOINT_URLS` to `false`, and points every
service-specific `AWS_ENDPOINT_URL_<SERVICE>` set in prova's own environment at the emulator. So a
process given `env` reaches the emulator even when its caller holds a real session or a service
endpoint of its own. An older SDK that ignores `AWS_ENDPOINT_URL` needs the endpoint configured in
the code under test. `env` also sets `AWS_CLI_SESSION_ID_DISABLED` to `true`, so AWS CLI 2.36.14
and later keep no session database (`~/.aws/cli/cache/session.db`). `aws(args)` runs the AWS CLI
with `env`.

<!-- claim: caller-home -->
`aws(args)` runs the AWS CLI with the caller's `HOME` and `PATH`, so a CLI found through a
`HOME`-relative shim (asdf, mise, pyenv, a `pip --user` install) still works.

<!-- claim: account-name -->
A request may name the account with `account_name`. The emulator then answers that name from
`account get-account-information`.

<!-- claim: hermetic -->
Nothing under the caller's `~/.aws` is created, changed or removed by the package, `aws(args)`
included, while the emulator runs or when it stops. The certificate, config and credentials files
live in the scope's own directory. This holds for the AWS CLI 2.36.14 and later, which `env` keeps
from writing its session database, and for a CLI that keeps none. An AWS CLI older than 2.36.14
ignores that setting and may still write `~/.aws/cli/cache/session.db`.

<!-- claim: teardown -->
When the scope ends, the container is removed, and the emulator's state with it.

## Serving AWS

<!-- claim: serves-aws -->
Through `env`, the AWS CLI works against the emulator as it does against AWS: a bucket created and
an object put through it read back unchanged.
