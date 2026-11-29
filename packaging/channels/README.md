# Channel locks (ADR 0013)

`stable.lock` names the exact package files the stable channel serves (one
SHA-256 per file) and `soak_until`, the time from which it may. It is
written by the Promote workflow in a draft pull request and published to
stable by the same workflow once merged and due. Procedure:
[docs/RELEASING.md](../../docs/RELEASING.md#promoting-to-stable-adr-0013).
No lock yet means stable is not served.
