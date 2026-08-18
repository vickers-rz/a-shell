# a-Shell SSH server harness

This macOS-only executable validates the SSH transport, Ed25519 public-key
authentication, exec requests, stdout, stderr, and exit status without requiring
an iOS build destination.

Run it from this directory:

```sh
swift run ashell-ssh-harness
```

In another terminal:

```sh
ssh -p 2222 -o StrictHostKeyChecking=no ashell@127.0.0.1 \
  'printf "stdout\\n"; printf "stderr\\n" >&2; exit 7'
```

By default it authorizes `~/.ssh/id_ed25519.pub`. Override configuration with
`ASHELL_AUTHORIZED_KEY`, `ASHELL_SSH_USERNAME`, `ASHELL_SSH_PORT`, and
`ASHELL_HOST_KEY`.
