# Referencia rápida del esquema OpenManager (v1)

Resumen de las reglas reales que aplica `OmPackageSecurity.kt` en OpenManager para añadir nuevos plugins (`.omplugin`) y temas (`.omtheme`) a este repositorio.

## Estructura de carpetas

```text
.
├── plugins/<slug>/
│   ├── manifest.json     # obligatorio
│   └── icon.png          # opcional (PNG/WebP cuadrado 96–512 px; 288 recomendado)
├── themes/<slug>/
│   ├── manifest.json     # obligatorio
│   ├── icon.png          # opcional
│   └── icons/*.png|webp  # iconos personalizados para cada slot
├── packages/                 # generado por scripts/build_registry.py
├── registry.json         # generado por scripts/build_registry.py
└── scripts/build_registry.py
```

## Límites del paquete ZIP

- **Plugins (`.omplugin`)**: máx. 64 entradas, máx. 8 MB descomprimido (4 MB en OpenManager < 3.8.20).
- **Temas (`.omtheme`)**: máx. 128 entradas, máx. 8 MB descomprimido.
- Sin symlinks, sin `..`, sin ZIP64, sin cifrado, ratio ≤ 50×, nombres UTF-8 únicos (sin colisiones por mayúsculas/minúsculas).
- `build_registry.py` usa `ZIP_STORED` y timestamp fijo para generar paquetes reproducibles.

## Plugins (`.omplugin`)

- **Permisos permitidos**: `terminal.exec`, `file.read`, `editor.selection`, `network.https`, `clipboard.write`.
- **Tipos de acción**:
  - `file_action` — sobre archivos locales (`menuOnly: true` para no interceptar el toque normal).
  - `folder_action` — menú contextual de carpeta (solo `terminal_command`).
  - `editor_selection` — sobre texto seleccionado en el editor.
- **Runners**:
  - `terminal_command`: `commandTemplate` (placeholders `{path}`, `{dir}`, `{name}`, `{stem}`, `{ext}`, `{setting.KEY}`, `{input.KEY}` se entrecomillan solos; **no** los envuelvas en comillas). Prohibido `$'`, `((`, `<<`.
  - `http_translate`: solo `editor_selection`, `endpoint` HTTPS público.
  - `copy_transformed`: solo `editor_selection`, `transform` (`uppercase`, `lowercase`, `trim`, `base64_encode`, `base64_decode`, `url_encode`, `url_decode`, `sha256`).
  - `open_url`: solo `editor_selection`, `urlTemplate` HTTPS público con host fijo.
- **Ajustes (`settings`, máx. 24)**: `string`, `bool`, `select`, `int`, `folder`. Claves especiales: `use_root` (en plugins sin `tool`), `all_storage` (obligatorio `false` en `runtime: "system"`), `start_dir`.
- **Inputs de acción (`inputs`, máx. 24, solo `terminal_command`)**: `string`, `bool`, `select`, `int`, `link`, `file`.
- **Plugins con programa (`tool`)**: `runtime` en `linux` (Alpine), `system` (rootfs propio con `images` + `sha256` + `folder`), o `android` (JSON `release` con `version`, `url`, `sha512`). Máx. 16 comandos; `install` ≤ 16 000 chars sin caracteres de control salvo `\n`.
- **Versiones mínimas útiles (`minVersionCode`)**: `243` (`tool`/`folder_action`/`folder`), `244` (`ui: "proxy_check"`), `256` (`linux-ubuntu` / `runtime: "system"`), `259` (`inputs`, `menuOnly`, `translations` extendidas).

> Nota: los plugins con `"code": "java_tools" | "key_attestation" | "mcp"` están fijados por SHA-256 dentro del APK oficial de OpenManager y no pueden distribuirse personalizados desde repositorios de terceros.

## Temas (`.omtheme`)

- **Modos**: `dark`, `light`, `amoled`, `any`.
- **Tokens de color (`#RRGGBB` o `#AARRGGBB`)**: `accent`, `toolbarBg`, `appBarBg`, `activePanelBg`, `inactivePanelBg`, `paneDivider`, `bottomBarBg`, `drawerBg`, `drawerHeaderBg`, `drawerCircleBg`, `dialogBg`, `cardBg`, `screenBg`, `textPrimary`, `filePrimaryText`, `textSecondary`, `iconTint`, `drawerIconTint`, `dividerLineColor`.
- **Slots de iconos**: `terminal_send`, `terminal_stop`, `terminal_audit`, `terminal_copy`, `terminal_more`, `nav_about`, `nav_exit`, `nav_terminal`, `nav_editor`, `nav_apps`, `nav_settings`, `toolbar_back`, `toolbar_menu`, `toolbar_more`, `bottom_home`, `bottom_add`, `bottom_swap`.

## Comandos del generador

```bash
# Construye dist/ y registry.json (detecta el repo desde git remote o GITHUB_REPOSITORY)
python3 scripts/build_registry.py

# Forzar repo/rama manualmente
python3 scripts/build_registry.py --repo usuario/mi-repo --branch main

# Solo validar sin modificar archivos
python3 scripts/build_registry.py --check
```
