---
name: verify
description: Verify built packages
argument-hint: "ARTIFACT... [--require-checksum]"
---
Run this in the shell from the current directory:

```sh
packager verify $ARGUMENTS
```

Report which packages passed. If one failed, show the message and the likely cause.
