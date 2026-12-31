# JinPluginsOPM

Repositorio personal de plugins (`.omplugin`) y temas (`.omtheme`) para **OpenManager**.

Añádelo en OpenManager → **Menú lateral → Plugins y temas → Repos → Añadir repositorio**:

```text
JINROO1/JinPluginsOPM
```

## Plugins incluidos

| Plugin | Versión | Tipo | OpenManager mín. |
| :--- | :---: | :---: | :---: |
| **Android IDE + Pi-Agent** (`org.personal.android-ide`) | `1.5.0` | `system` (Ubuntu 26.04) | `3.8.20` (`259`) |

> Nota sobre **`pi-bansos`**: desde `1.5.0` la actualización desinstala automáticamente `bansos-router` y `pi-bansos-router` (`/bansosr`) y deja **únicamente `pi-bansos` (`/bansos`)** con **WARP `/64` + relay activos por defecto**. Como no incluye un relay público integrado, introduce tu propia URL en los ajustes (o ejecuta `/bansos deploy` / `bansos relay use <URL>`).

## Cómo añadir nuevos plugins o temas

1. Crea `plugins/<nombre>/manifest.json` (y `icon.png` opcional) o `themes/<nombre>/manifest.json`.
2. Haz `git push` a `main`: el workflow `.github/workflows/build-registry.yml` valida, genera `packages/*.omplugin` y actualiza `registry.json` automáticamente.
3. Consulta [`SCHEMA.md`](SCHEMA.md) para ver todas las reglas y límites.

> Nota: los paquetes compilados se guardan en **`packages/`** en lugar de `dist/` para no chocar con `.gitignore`.
