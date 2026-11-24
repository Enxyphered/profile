---
name: import-webdev-ui
description: >-
  Use this skill when the user specifies an approved UI/UX design or component
  experiment from C:\Users\Shaamil\Desktop\WebDev to port into odnet-app.
---

# Import UI/UX From WebDev Workflow

Use this runbook when porting a user-selected UI/UX look, feel, layout, or component from `C:\Users\Shaamil\Desktop\WebDev` into production `odnet-app` code.

## 1. Confirm Scope & Respect Boundaries

1. **Read-Only Reference**: Treat `C:\Users\Shaamil\Desktop\WebDev` strictly as a read-only design source. Never edit files inside `WebDev` unless explicitly asked.
2. **Exact Selection Only**: Confirm which specific HTML/CSS file(s) or section(s) in `C:\Users\Shaamil\Desktop\WebDev` the user instructed you to import. Do not pull in unrelated experiments or placeholder copy.
3. **Domain Neutrality**: Strip all prototype/dummy text, names, and demo data from `WebDev`; replace them with typed `@props(...)` and real application data for the target slice.

## 2. Inspect the Selected `WebDev` Files

Read the target `.html` file and its linked `.css` file(s) in `C:\Users\Shaamil\Desktop\WebDev`:

- Identify **design tokens** (`:root` / `.dark` CSS custom properties: surfaces, borders, text/ink colors, accents, font families, type scale, radii).
- Identify **external font links** (e.g. Google Fonts) or font fallbacks used in `<head>`.
- Identify **layout & component styles** (grid/flex structure, states, transitions, animations, scrollbars).
- Identify **interactive patterns**:
  - Zero-JS CSS/HTML patterns (e.g., `<details>`/`<summary>`, `:has()`, CSS variables, anchor links).
  - Any `<script>` blocks that must be adapted to real routes, HTMX, or minimal progressive enhancement.
- Identify **inline SVGs** and accessibility attributes (`aria-label`, `role`, `:focus-visible`).

## 3. Port Stylesheets Into `static/css/`

1. **Shared Tokens vs. Feature Styles**:
   - Place shared color/typography/spacing variables and base resets into a shared base stylesheet (e.g. `static/css/tokens.css` or `static/css/base.css`) so multiple vertical slices stay visually cohesive without colliding resets.
   - Place feature-specific or component-specific CSS either in modular files under `static/css/<slice>.css` or cleanly namespaced classes in a shared stylesheet.
   - Avoid duplicating global `* { box-sizing: border-box; ... }` or `body { ... }` rules across slice stylesheets.
2. **Check `.gitignore` and `build.bat` Compatibility**:
   - `.gitignore` ignores `output/` and leaves `static/css/styles.css` tracked for plain CSS setups.
   - If you are porting plain CSS from `WebDev` (without Tailwind `input.css`), place stylesheets in modular files (e.g., `static/css/tokens.css` + `static/css/<slice>.css`) or update `static/css/styles.css`.
   - If using Tailwind (`input.css`), `build.bat` compiles `input.css` -> `static/css/styles.css` automatically; uncomment `static/css/styles.css` in `.gitignore` if you do not want compiled output tracked, and ensure custom `WebDev` CSS tokens/utilities are imported cleanly in `input.css`.
3. **Verify Static Route Paths & Limits**:
   - Check `http.server_static(...)` in `src/main.odin`. With mount prefix `"/"` to `"static"`, `static/css/foo.css` is served at `/css/foo.css`.
   - Keep total static files under `odnetlib.MAX_CACHED_FILES` (128) and ensure each CSS file size fits within `cfg.send_buffer_size` (increase `send_buffer_size` in `src/main.odin` if any CSS/HTML exceeds 16 KB!).

## 4. Translate Markup Into `.odhtml` Templates

1. **Decide Placement**:
   - Shared chrome (document `<head>`, navigation rail/bar, page shell, reusable buttons/inputs) -> `src/shared/ui/templates/` (`package ui`).
   - Feature-specific sections/views -> `src/features/<slice>/templates/` (`package <slice>`).
2. **Parameterize & Escape**:
   - Define explicit `@props(...)` for all dynamic content, active states, URLs, and lists.
   - Remember `{var}` in `.odhtml` is **unescaped**; escape any dynamic user/external text with `odnet_html.escape_string` before rendering.
   - Escape literal `{`, `}`, and `@` inside inline `<style>` or `<script>` blocks in `.odhtml` using `{{`, `}}`, `@@` (or better yet, keep CSS/JS in `static/`).
3. **Wire Interactive Elements to Backend Slices**:
   - Replace static `<form>` placeholders (`type="button"`, `action="#"`) with real `method`/`action` (or HTMX attributes) matching slice routes in `routes.odin`.
   - Preserve semantic HTML, keyboard navigation, and focus rings from the `WebDev` prototype.

## 5. Regenerate, Build, and Visually Verify

Follow `.agents/skills/build-and-verify/SKILL.md` to regenerate `template_gen.odin`, build `output/app.exe`, and verify that all HTML pages and `/css/...` assets return `200 OK` without truncation or missing styles.
