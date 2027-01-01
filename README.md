# JinPluginsOPM

Repositorio personal de plugins (`.omplugin`) y temas (`.omtheme`) para **OpenManager**.

Añádelo en OpenManager → **Menú lateral → Plugins y temas → Repos → Añadir repositorio**:

```text
JINROO1/JinPluginsOPM
```

## Plugins incluidos

| Plugin | Versión | Tipo | OpenManager mín. |
| :--- | :---: | :---: | :---: |
| **Android IDE + Pi-Agent** (`org.personal.android-ide`) | `2.2.0` | `system` (Ubuntu 26.04 modular) | `3.8.20` (`259`) |

> **Entorno modular (un solo Ubuntu)**: desde `2.0.0` puedes activar bajo demanda —sin duplicar Ubuntu— los módulos **Rust**, **Go**, **Web / React Native (Expo)**, **Python Data & API (`uv`/`ruff`)**, **Self-Hosting (`caddy` + `cloudflared` + `sqlite3`)**, **Ingeniería inversa APK (`jadx` + `apktool`)** y **Blood** (`v0.0.28`, `clang` + `lld`) desde los ajustes o con `android-modules install <módulo>`. Todos vienen **apagados por defecto**.
> **Comprobar y actualizar todo**: desde `2.1.0`, tanto OpenManager (acciones **Comprobar actualizaciones de herramientas** y **Actualizar todas las herramientas...**) como Pi-Agent (`android_modules` con `check_updates`/`update` y `/android-update`) pueden comprobar y actualizar herramientas base y módulos instalados.
> **Almacenamiento L/E y ADB/root**: OpenManager no admite un permiso `file.write` ni ejecutar `proot` desde una terminal root. Activa **Usar todo mi almacenamiento (lectura y escritura)** (`all_storage`) para L/E completa en `/storage` y `/sdcard`. Para instalar APKs, leer `logcat` o usar root real (`adb shell su -c`) desde el agente: en dispositivos con root ejecuta una vez `su -c 'setprop service.adb.tcp.port 5555 && stop adbd && start adbd'` en la terminal root de OpenManager (y autoriza `Shell`/UID 2000 en Magisk/KernelSU/APatch si deseas `root_shell`); sin root usa **Emparejar ADB inalámbrico** (Android 11+).
> **Detección en vivo**: OpenManager no permite que un contenedor Ubuntu active por sí solo los interruptores (`bool`) de los ajustes; usa **Módulos detectados (en vivo) → Elegir** (desde `2.0.1`) o `android-modules live` / `status` para consultar el estado real de los módulos instalados (incluidos los que instala Pi-Agent).
> **Nota sobre `pi-bansos`**: cualquier instalación incluye únicamente `pi-bansos` (`/bansos`) con **WARP `/64` + relay activos por defecto**. Como no incluye un relay público integrado, pon tu propia URL en los ajustes (o ejecuta `/bansos deploy`).

## Cómo añadir nuevos plugins o temas

1. Crea `plugins/<nombre>/manifest.json` (y `icon.png` opcional) o `themes/<nombre>/manifest.json`.
2. Haz `git push` a `main`: el workflow `.github/workflows/build-registry.yml` valida, genera `packages/*.omplugin` y actualiza `registry.json` automáticamente.
3. Consulta [`SCHEMA.md`](SCHEMA.md) para ver todas las reglas y límites.

> Nota: los paquetes compilados se guardan en **`packages/`** en lugar de `dist/` para no chocar con `.gitignore`.
