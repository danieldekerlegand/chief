# chief-view

A read-only web page of what every loop is doing, across your machines, over your own Tailscale network. It cannot start, stop
or change anything.

[Set it up](../../docs/guides/chief-view.md) · [the design](../../docs/explanation/read-only-view.md) · [who can read it](../../docs/explanation/remote-access.md)

| | |
|---|---|
| `src/`, `page/` | the program, and the page inside it |
| `net/` | the crate it is built on: request heads, caller identity, SHA-256. It starts no process and writes no file |
| `tests/`, `page-tests/` | `tests/isolation.rs` holds it to being read-only |
| `build.sh`, `install.sh`, `service/` | packaging for macOS and Linux; `test/view.sh` tests them |

A field leaves a machine only by being in the tables in `src/pick.rs`.

```bash
cargo test --manifest-path apps/view/Cargo.toml
```
