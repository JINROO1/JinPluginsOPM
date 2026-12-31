# JinPluginsOPM

Repositorio personal de plugins (`.omplugin`) y temas (`.omtheme`) para **OpenManager**.

Añádelo en OpenManager → **Menú lateral → Plugins y temas → Repos → Añadir repositorio**:

```text
JINROO1/JinPluginsOPM
```

## Plugins incluidos

| Plugin | Versión | Tipo | OpenManager mín. |
| :--- | :---: | :---: | :---: |
| **Android IDE + Pi-Agent** (`org.personal.android-ide`) | `1.4.0` | `system` (Ubuntu 26.04) | `3.8.20` (`259`) |

> Nota sobre **WARP y relay**: desde `1.4.0` se instalan juntos `pi-bansos` (`/bansos`, motor WARP `/64` con `wgcf` + `wireproxy` sin root y relay) y `pi-bansos-router` (`/bansosr`, daemon `bansos-router`). Ambos **Activar WARP en pi-bansos** y **Activar relay de Bansos** vienen activos por defecto. Como no incluyen un relay público integrado, introduce tu propia URL en los ajustes (o ejecuta `/bansos deploy` / `bansos relay use <URL>`).

## Cómo añadir nuevos plugins o temas

1. Crea `plugins/<nombre>/manifest.json` (y `icon.png` opcional) o `themes/<nombre>/manifest.json`.
2. Haz `git push` a `main`: el workflow `.github/workflows/build-registry.yml` valida, genera `packages/*.omplugin` y actualiza `registry.json` automáticamente.
3. Consulta [`SCHEMA.md`](SCHEMA.md) para ver todas las reglas y límites.

> Nota: los paquetes compilados se guardan en **`packages/`** en lugar de `dist/` para no chocar con `.gitignore`.
