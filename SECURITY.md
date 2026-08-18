# Security notes for this fork

## User-specific credentials

This repository must not contain Apple account credentials, provisioning
profiles, signing private keys, device identifiers, SSH private keys, personal
SSH public keys, or user-specific Team and Bundle identifiers.

The SSH server reads `AShellSSHAuthorizedKey` from the processed application
Info.plist. Supply it locally at build time with:

```sh
ASHELL_SSH_AUTHORIZED_KEY="$(cat ~/.ssh/id_ed25519.pub)"
```

Never pass the private key file to the build.

## Upstream development TLS certificate

The upstream a-Shell source tree publicly includes `localCertificate.pfx` and
`localCertificateKey.pem` for its self-signed localhost HTTPS server. Their
password is present in upstream source code, so they are public development
assets, not confidential credentials. Do not reuse them for any external or
production service.

## Network exposure

The experimental SSH server listens on port 2222 on available interfaces and
uses one Ed25519 authorized public key. Use it only on trusted networks, keep
a-Shell in the foreground during a session, and rebuild when rotating the key.

The terminal transcript can contain commands, paths, tokens, and command
output. It is capped at 1 MiB and kept in process memory, but data copied to an
SSH client must still be treated as sensitive.
