---
name: build-and-verify
description: >-
  Use this skill to regenerate .odhtml templates with odnetgen, compile Tailwind CSS
  if configured, build the Odin server, run tests, and smoke-test HTTP responses.
---

# Build and Verify Workflow

Run this workflow after modifying `.odhtml` templates, `.odin` source files, `build.bat`, or `static/` assets.

## 1. Check Template Discovery Coverage

- `odnetgen` (run without flags) recursively scans the workspace for any directory containing a `templates/` (or `template/`) folder with `.odhtml` files and generates `template_gen.odin` in that directory's Odin package.
- Check `build.bat`: currently it only executes `odnetgen` if `templates` or `src\templates` exists. If `src\templates` has been removed in favor of `src\features\<slice>\templates` or `src\shared\ui\templates`, update `build.bat` (or run `output\odnetgen.exe` directly) before building Odin.

## 2. Regenerate Templates & Build

Run the full build from the project root:

```cmd
.\build.bat
```

Or run steps individually when diagnosing an issue:

1. Regenerate templates across all discovered packages:
   ```cmd
   .\output\odnetgen.exe
   ```
   Verify the output lists every expected `templates/` target and its detected Odin package name.
2. Type-check Odin code without linking:
   ```cmd
   odin check src
   ```
3. Build release binary:
   ```cmd
   odin build src -out:output\app.exe -o:speed
   ```

## 3. Run Unit & Slice Tests

Run tests for each affected package (Odin tests per-package):

```cmd
odin test src/features/<slice_name>
odin test src/shared/<package_name>
```

Note: Only run `odin test lib/odnet/odnetlib` or `odin test lib/odnet/odnetlib/html` if verifying the underlying HTTP/HTML library; never modify `lib/odnet/`.

## 4. Smoke-Test the Running Server

1. Start `output\app.exe` and confirm startup logs show no route collision panics and the server is listening on the configured port.
2. Request each changed HTML route and static CSS/JS asset (e.g. via `Invoke-WebRequest` in PowerShell or browser):
   - Confirm `200 OK` (or expected redirect/status) and `Content-Type` (`text/html; charset=utf-8`, `text/css; charset=utf-8`).
   - Confirm responses are **complete and not truncated or dropped**: if a page or asset fails with an empty/reset connection, check whether its serialized headers + body exceed `cfg.send_buffer_size` (default `16384` bytes in `odnetlib.DEFAULT_CONFIG`).
   - Stop any temporary server process started during verification once checks are complete.
