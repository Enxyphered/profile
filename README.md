# Personal Website

This is my personal website project, built in [Odin](https://odin-lang.org/) using [`odnet`](https://github.com/Enxyphered/odnet) (`odnetlib` for HTTP routing/serving and `odnetgen` for `.odhtml` templates).

## Prerequisites

- [Odin compiler](https://odin-lang.org/docs/install/) installed and added to your `PATH`.
- Git submodules initialized:
  ```cmd
  git submodule update --init --recursive
  ```
- Environment variables configured: copy `example.env` to `.env` and fill in your values.
- `libcurl` (`lib/curl/libcurl-x64.dll` and `lib/curl/libcurl.dll.a`) for outbound HTTP/email/SMS requests.

## `.odhtml` Tooling & Setup (`odnet`)

In order to properly use `.odhtml` templates (compiling templates with `odnetgen` and getting syntax highlighting, autocomplete, and error checking in VS Code via `odhtml_lsp`), you may need to run the setup scripts / tooling from the [`odnet` repository](https://github.com/Enxyphered/odnet).

Refer to the [`odnet` README](https://github.com/Enxyphered/odnet#readme) for:
- Installing/building `odnetgen`
- Setting up the `odhtml_lsp` VS Code extension

## Build & Run

```cmd
build.bat
output\app.exe
```
