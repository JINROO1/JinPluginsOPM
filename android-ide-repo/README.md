# Personal OpenManager Plugins

Repositorio personal de plugins (`.omplugin`) y temas (`.omtheme`) para **OpenManager**.

## Plugins incluidos

| Plugin | Versión | Tipo | OpenManager mín. | Descripción |
| :--- | :---: | :---: | :---: | :--- |
| **Android IDE + Pi-Agent** (`org.personal.android-ide`) | `1.1.0` | `system` (Ubuntu 26.04) | `3.8.20` (`259`) | Toolchain Android ARM64/x86_64 completa (`aapt2`, `adb`, `d8`, `apksigner`, `android-sign`, debug keystore automático, NDK 27/28 + `clangd`, CMake, Ninja, LLDB, Kotlin 2.5, Gradle 8.13 con `gradlew` automático, Hermes opcional), `code-server` preconfigurado y **Pi-Agent** con **`bansos-router` + `pi-bansos-router`**. |

## Cómo publicar este repositorio en GitHub

1. Crea un repositorio público nuevo en GitHub (por ejemplo `tu-usuario/openmanager-plugins`).
   > El repo debe ser **público** para que OpenManager pueda leer `registry.json` y descargar los `.omplugin` desde `raw.githubusercontent.com`.
2. Inicializa git y sube el contenido de esta carpeta:
   ```bash
   git init -b main
   git add .
   git commit -m "feat: add android-ide plugin and registry"
   git remote add origin https://github.com/TU-USUARIO/TU-REPO.git
   git push -u origin main
   ```
3. En GitHub, ve a **Settings → Actions → General → Workflow permissions** y activa **Read and write permissions**.
   - El workflow `.github/workflows/build-registry.yml` detectará automáticamente `TU-USUARIO/TU-REPO`, validará todos los manifiestos, generará `dist/*.omplugin` y actualizará `registry.json` en cada `push`.
4. (Opcional) Si prefieres generarlo localmente:
   ```bash
   python3 scripts/build_registry.py
   python3 scripts/build_registry.py --check
   ```

## Cómo añadir tu repositorio en OpenManager

1. Abre OpenManager → **Menú lateral → Plugins y temas → Repos → Añadir repositorio**.
2. Escribe `TU-USUARIO/TU-REPO` (o la URL completa de GitHub).
3. Abre **Android IDE + Pi-Agent** e instálalo.

> Para probar cambios sin subir a GitHub, usa **Menú ⋮ → Importar archivo** y selecciona `dist/android-ide-1.1.0.omplugin`.

## Cómo añadir nuevos plugins o temas

1. Crea una carpeta en `plugins/<mi-plugin>/` (con `manifest.json` e `icon.png` opcional) o en `themes/<mi-tema>/`.
2. Sube el campo `version` cada vez que actualices un paquete existente.
3. Haz `git push`: GitHub Actions validará el esquema y actualizará `dist/` y `registry.json` automáticamente.
4. Consulta [`SCHEMA.md`](SCHEMA.md) para ver todos los campos, permisos, runners y límites permitidos.
