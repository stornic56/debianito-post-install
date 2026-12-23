# Análisis: Debianito

Fecha: 2026-12-23 · Alcance: repositorio completo · Basado en: commit `e7b474a` (main == origin/main, árbol limpio)
Método: lectura directa del código + greps dirigidos repo-wide. Todo hallazgo lleva cita `archivo:línea`.

---

## 1. Stack y Versiones

| Elemento | Valor | Fuente |
|---|---|---|
| Lenguaje | Bash 4+ (`declare -A`, `${var,,}`, `[[ ]]`) | `modules/utils.sh:57`, `modules/gpu/_helpers.sh:30` |
| UI | `whiptail` (única dependencia de TUI) | `modules/utils.sh:668-740` |
| Plataforma soportada | Debian 11 / 12 / 13 únicamente | `modules/utils.sh:195-203` |
| Modo no interactivo | `--yes`, `--allow-destructive` | `debianito.sh:22-63` |
| CI | `debian:trixie` + shellcheck `--severity=warning` + bats | `.github/workflows/ci.yml:1-18` |

### Métricas

| Métrica | Valor |
|---|---|
| Bash total | 10.048 líneas / 55 archivos |
| Núcleo | `modules/utils.sh` = 1.016 líneas (**10,1 %** del total) |
| Entry point | `debianito.sh` = 287 líneas |
| Funciones | 284 definidas; **0 huérfanas** (verificado repo-wide) |
| Tests | 1.115 líneas, 55 `@test` → cobertura ≈ 19 % de funciones |
| Docs | 2.717 líneas / 14 archivos |
| Bypass de capa UX | 151 llamadas raw a `sudo apt` / `sudo systemctl` / `whiptail` fuera de `utils.sh` |
| `\|\| true` en módulos | 75 |

---

## 2. Jerarquía y Estructura

```
debianito.sh:3          set -euo pipefail (solo en el entry point)
debianito.sh:79-80      EAGER: modules/utils.sh + modules/hw_detect.sh
debianito.sh:86-90      EAGER-condicional: modules/bullseye/{legacy,repos,extras}.sh
utils.sh:68-121         _load_module(): carga lazy con dependencias declaradas
                        → los 45 módulos restantes se sourcean on-demand
```

### Mapa de directorios

| Ruta | Propósito | Líneas |
|---|---|---|
| `debianito.sh` | Entry point, CLI, dispatcher de menú, trap de señales | 287 |
| `modules/utils.sh` | Estado global, detección, TUI, apt, red, idioma | 1.016 |
| `modules/hw_detect.sh` | Arrays globales de dispositivos PCI/USB | 82 |
| `modules/gpu*.sh`, `modules/gpu/` | Stack gráfico AMD/Intel/NVIDIA | 1.148 |
| `modules/repos*` | Repositorios APT, migración de formato, detección | 1.063 |
| `modules/extras/` (22 archivos) | Catálogo de software por categoría | 1.834 |
| `modules/bullseye/` (3 archivos) | Rama paralela Debian 11 | 1.071 |
| `modules/desktops/` (4 archivos) | Instaladores de entornos de escritorio | 587 |
| `modules/gaming*` | Steam, Heroic, tools, 32-bit | 510 |
| `modules/system/` | Audio, preferencias | 240 |
| `tests/` | Suite BATS | 1.115 |

---

## 3. Reglas y Configuración

- El estilo del repo impone estilo Bash con funciones en `snake_case`, prefijo `_` para helpers privados, y bloques de cabecera `# ---` como separadores (`utils.sh` en todo su cuerpo).
- Toda función de UI debe pasar por los helpers de `utils.sh:668-740`; esta convención está documentada en comentarios (`utils.sh:664-667`).
- `shellcheck` bloquea el CI con severidad `warning`.

**Divergencias config ↔ código observadas:**
- La convención "toda operación de paquete pasa por `_run_cmd`" está documentada pero incumplida en 151 sitios (§9).
- `set -euo pipefail` se declara solo en el entry point; los módulos heredan el modo pero lo pierden bajo cualquier `|| true` del dispatcher (§6, bug histórico en `debianito.sh:189-190`).

---

## 4. Especificaciones Existentes

| Documento | Cubre | Estado vs código |
|---|---|---|
| `docs/gpu.md` (290) | AMD/Intel/NVIDIA, versión × arquitectura | Vigente |
| `docs/repos_config.md` (303) | Repos, migración deb822 | Vigente |
| `docs/zram.md` (294) | zram | Vigente |
| `docs/quickstart.md` (330) | Flujo de usuario | Vigente |
| `docs/system_prefs.md` (216) | Preferencias | Vigente |
| `docs/gaming.md` (150), `docs/kernel.md` (152), `docs/retroarch.md` (163) | Áreas específicas | Vigente |
| `docs/firmware.md` (103), `docs/boot.md` (80), `docs/swap.md` (77), `docs/system_info.md` (49), `docs/user_priv_feed.md` (95), `docs/desktops_display.md` (136) | Áreas específicas | Vigente |

**Gap documental**: `extras` (1.834 líneas, el mayor subsistema), `programming`, `office` y `rescue` no tienen documento propio. `modules/rescue.sh` (189 líneas) modifica GRUB — la operación de mayor riesgo del repositorio — sin spec asociada.

---

## 5. Flujos de la Aplicación

### Flujo A — Arranque

```
debianito.sh:52-63    parseo CLI
debianito.sh:79-80    source eager (utils, hw_detect)
debianito.sh:86-90    source condicional bullseye/*
debianito.sh:108      trap INT/TERM → _on_interrupt
debianito.sh:258-259  check_root / check_sudo
debianito.sh:260-268  auto-instalación de whiptail si falta
debianito.sh:274      detect_debian_version()
debianito.sh:277-279  check_bullseye_archive_phase() (solo Debian 11)
debianito.sh:287      main_menu()
```

### Flujo B — Dispatch de menú

```
main_menu() [debianito.sh:113]
  └─ while true
      ├─ sudo -v (keepalive) [debianito.sh:122]
      ├─ _menu 14 opciones [debianito.sh:125-140]
      ├─ case: _load_module <name> || continue  [debianito.sh:144-250]
      ├─ módulo ejecuta su propia TUI
      ├─ STATE_REFRESHED=true → refresh_system_state()  [utils.sh:1010]
      └─ 4 ramas (4, 5, 8, 11) bifurcan por DEBIAN_VERSION=11 → *_bullseye
```

### Flujo C — Detección diferida

```
utils.sh:1003  _ensure_state_detected()  → si STATE_DETECTED=0:
utils.sh:992   _run_detection_battery(): lspci → gpu → red → display
                                          → storage → DE → audio → cpu/ram → kernel
utils.sh:1006  STATE_DETECTED=1
```

### Flujo D — Operación de paquete (patrón canónico)

```
_run_cmd(title, cmd, msg)  [utils.sh:746-760]
  ├─ echo "[+]" + separador
  ├─ bash -c "$command" → captura rc
  ├─ imprime Done / Failed (exit code: N)
  ├─ _pause
  └─ return rc  → el caller decide abortar
_confirm_install_list → arma _SELECTION_CONFIRMED → _install_pkg no re-pregunta
```

### Estado de sesión compartido

| Variable | Definida | Mutada por | Leída por |
|---|---|---|---|
| `STATE_DETECTED` | `utils.sh:42` | `_ensure_state_detected:1006`, `refresh:1015` | `_ensure_state_detected:1004` |
| `APT_UPDATED` | `utils.sh:35` | `_ensure_apt_updated:964+` | idem |
| `_NET_STATUS` | `utils.sh:46` | `_check_network:931` | `_require_network:944` |
| `LSPCI_OUTPUT` | `utils.sh:38` | `_init_lspci_cache:293` | `detect_gpu`, `_is_hybrid_laptop` |
| `_LOADED_MODULES` | `utils.sh:57` | `_load_module:119` | `_load_module:75` |
| `_SELECTION_CONFIRMED` | `utils.sh:52` | `_confirm_install_list`, `_install_pkg` | `_install_pkg` |
| `NVIDIA_DRIVER_MODE` | `gpu.sh:11` | flujo NVIDIA | resumen/estado |
| `NVIDIA_SELECTED_VERSION` | `gpu.sh:13` | `_show_nvidia_version_menu` | flujo NVIDIA |
| `REPO_BACKUP_DIR` | `repos.sh:6` | backup/restore | restore |
| `BULLSEYE_USE_ARCHIVE(_CHECKED)` | `bullseye/legacy.sh:5-6` | `check_bullseye_archive_phase` | idem |

---

## 6. Requisitos Observados (EARS)

- El sistema **deberá** rechazar versiones distintas de Debian 11/12/13 con mensaje y `exit 1`. (`utils.sh:195-203`)
- Cuando falte `whiptail`, el sistema **deberá** intentar instalarlo y abortar si no se consigue. (`debianito.sh:260-268`, `:281-284`)
- Cuando el usuario pulse Ctrl+C, el sistema **deberá** restaurar los repositorios previos y limpiar temporales. (`debianito.sh:95-108`)
- El sistema **deberá** cargar cada módulo como máximo una vez por sesión. (`utils.sh:75`, `:119`)
- El sistema **deberá** cargar primero las dependencias declaradas de un módulo. (`utils.sh:94-110`)
- Mientras la detección no se haya ejecutado, el sistema **deberá** aplazarla hasta el primer uso. (`utils.sh:1003-1007`)
- `_run_cmd` **deberá** devolver el código de salida del comando ejecutado. (`utils.sh:744-759`)
- Cuando el usuario seleccione un lote de paquetes, el sistema **deberá** confirmar el lote completo una sola vez. (`utils.sh:792-826`)
- `_run_cmd` **deberá** compartir implementación con toda operación de paquete. → **INCUMPLIDO** (151 sitios raw, §9).

---

## 7. Código Fuente: Módulos y Funciones Clave

### `modules/utils.sh` (1.016 líneas, 10,1 %)

| Bloque | Líneas | Responsabilidad |
|---|---|---|
| Estado global | 4-57 | Variables exportadas de sesión |
| `_load_module` | 68-121 | Carga lazy + grafo de dependencias |
| Pre-flight | 123-139 | `check_root`, `check_sudo` |
| Tiempo | 140-177 | `_ensure_time_synced` (NTP) |
| Detección OS | 179-204 | `detect_debian_version` |
| Versiones de paquete | 239-278 | `_get_pkg_version`, `pkg_versions`, `_get_installed_version`, `_get_backports_version`, `_state` |
| Detección hardware | 280-580 | GPU, red, display, storage, DE, audio, Intel gen |
| Backports | 582-662 | `is_backports_enabled`, `install_backports_or_stable` |
| TUI | 664-760 | `_confirm`, `_msg`, `_menu`, `_checklist`, `_pause`, `_run_cmd` |
| Instalación | 762-896 | `_install_pkg`, `_run_install_batch`, `_add_flathub_remote` |
| Idioma | 897-925 | `_detect_lang`, `_detect_lang_pkg` |
| Red | 927-957 | `_check_network`, `_require_network` |
| APT dedupe | 959-990 | `_ensure_apt_updated` |
| Detección diferida | 992-1016 | `_run_detection_battery`, `_ensure_state_detected`, `refresh_system_state` |

### `modules/gpu/` (1.148 líneas)

`gpu.sh` orquesta; `nvidia.sh` (386) implementa las ramas 470/535/550/590/595 con `cuda-keyring` en Trixie y `extrepo` en Bookworm; `nvidia_manage.sh` (60) desinstala; `_helpers.sh` (223) mapea Device ID → familia y detecta híbridos; `amd_intel.sh` (130) instala firmware y Mesa.

### `modules/repos*` (1.063 líneas)

`repos.sh` (653) menú de repos; `migrate.sh` (268) migración a deb822 con backup y restore; `repo_detect.sh` (142) detección de formato.

### `modules/bullseye/` (1.071 líneas)

Rama paralela completa para Debian 11: `legacy.sh` (234) con fase archive y drivers legacy, `extras.sh` (816), `repos.sh` (21). **Sin funciones homónimas** con los módulos modernos (0 coincidencias), pero duplica el objetivo funcional de `extras`.

---

## 8. Pruebas

| Archivo | `@test` | Cobertura |
|---|---|---|
| `tests/utils.bats` | 33 | `_get_pkg_version`, `pkg_versions`, `_get_backports_version`, `detect_network`, `_confirm`, `_branch_migration`, etc. |
| `tests/desktops.bats` | 15 | Sondas de sesión SDDM/kdm |
| `tests/repo_detect.bats` | 7 | `detect_repo_format` |
| `tests/test_helper.bash` | — | Mocks de sistema vía PATH |

**Gaps:** `repos.sh` (653 líneas, la operación más destructiva) sin tests directos; `gpu/` sin cobertura (matriz versión × arquitectura × kernel); `rescue.sh` (GRUB) sin cobertura. Cobertura global ≈ 19 % de las 284 funciones.

---

## 9. Observaciones No Funcionales

- **Manejo de errores**: `_run_cmd` devuelve rc y es el punto correcto de control (`utils.sh:746-760`), pero 151 sitios lo evitan. El dispatcher suprime rc con `|| true` (`debianito.sh:189-190`, `:151-243`), lo que neutraliza `set -e` en todo el subárbol de la rama elegida.
- **Logging**: no hay logging a archivo; toda la evidencia es salida de TUI. No existe modo `--log`.
- **Seguridad**: `sudo -v` keepalive en cada iteración (`debianito.sh:122`); operaciones destructivas protegidas por `ALLOW_DESTRUCTIVE` (`utils.sh` + `tests/utils.bats:15`); descarga de `cuda-keyring` sin verificación de checksum (`gpu/nvidia.sh:26-32`).
- **Rendimiento**: arranque con 2 sources eager + 1 condicional; detección diferida evita sondas costosas hasta el primer uso (`utils.sh:1003`); `_init_lspci_cache` garantiza una sola invocación de `lspci` por sesión (`utils.sh:293`).

---

## 10. Criterios de Aceptación Inferidos

> Todo lo de esta sección es **INFERENCIA** derivada del código, no de una spec formal.

- **INFERENCIA**: la carga lazy con grafo de dependencias (`utils.sh:94-105`) persigue arranque rápido y bajo acoplamiento; se infiere del comentario explícito en `utils.sh:59-67`.
- **INFERENCIA**: `_ensure_state_detected` existe para tolerar hardware que cambia tras una acción del menú; se confirma por el re-run forzado en `refresh_system_state` (`utils.sh:1012-1015`).
- **INFERENCIA**: la rama `bullseye/` se separó por divergencias de repositorio/paquetes (fase archive, drivers legacy), no por preferencia de estilo.

---

## 11. Incertidumbres y Preguntas

**NO-CONFIRMADO**
1. Número real de warnings de `shellcheck --severity=warning`: la herramienta no está instalada localmente; solo el CI lo valida.
2. Inventario de deuda por archivo de los 30 módulos no inspeccionados línea a línea: las secciones transversales se cerraron con grep, pero la tabla detallada por archivo está incompleta.
3. Intención original de los 151 bypasses (velocidad de escritura vs. decisión de diseño) no es deducible del código.

---

## 12. Observaciones y Recomendaciones (ADRs)

### [CRITICAL] La capa UX no es punto único de verdad — 151 bypasses

`_run_cmd` / `_msg` / `_confirm` son el contrato (`utils.sh:746`), pero 151 sitios llaman `sudo apt`, `sudo systemctl` o `whiptail` directamente. Peores ofensores: `repos.sh` (12), `repos/migrate.sh` (10), `extras/internet/internet.sh` (10), `desktop_display.sh` (9), `bullseye/extras.sh` (9), `extras/system/software_centers.sh` (8). Cada uno reproduce la clase de bug de "éxito falso" corregida en el flujo GPU.

### [REQUIRED] `utils.sh` monolítico (1.016 líneas) y completamente eager

Estado global, detección, TUI, apt, red e idioma en un solo archivo cargado al arrancar. `set -euo pipefail` vive solo en `debianito.sh:3`; cualquier `|| true` del dispatcher lo neutraliza.

### [REQUIRED] 75 `|| true` y 17 `sudo systemctl` raw en módulos

Supresión masiva de rc: un fallo de servicio o de repo puede presentarse como éxito. Requiere el tratamiento aplicado ya en GPU (`if ! _run_cmd …; then _msg_red`).

### [REQUIRED] Frontera Bullseye: 816 líneas paralelas

Un universo funcional duplicado (`bullseye/extras.sh`, 18 funciones). Todo cambio de comportamiento debe hacerse dos veces. Agravado por la fase archive (`bullseye/legacy.sh:17-20`).

### [OPTIONAL] State bleeding menor

`NVIDIA_DRIVER_MODE` / `NVIDIA_SELECTED_VERSION` (`gpu.sh:11-13`) no se reinician al reentrar; `GRUB_*` (`rescue.sh:88-97`) y `ALGO/SIZE` (`zram.sh:144-146`) se filtran al entorno.

### [OPTIONAL] Cobertura 19 %

Los 55 tests cubren `utils.sh` y `desktops`; `repos.sh` y `gpu/` casi carecen de cobertura.

---

### ADR-1 — Capa UX obligatoria en módulos nuevos; refactor incremental de los 151

- **Contexto**: la abstracción existe pero es opcional, así que no protege.
- **Decisión**: lint en CI (`grep 'sudo apt' modules/ | grep -v _run_cmd` como check) + migración por módulo, empezando por `repos.sh` y `desktop_display.sh`.
- **Trade-offs**: gana consistencia y errores visibles; pierde velocidad de escritura y toca 9 archivos grandes.

### ADR-2 — Partir `utils.sh` en archivos cohesivos con agregador

- **Contexto**: 1.016 líneas eager que todo módulo necesita completo.
- **Decisión**: dividir en subarchivos cohesivos; `utils.sh` los sourcea en orden de dependencias. Cero cambios en los call sites.
- **Trade-offs**: gana navegabilidad y testabilidad por unidad; pierde 1 indirección de lectura y obliga a respetar el orden interno.

### ADR-3 — Congelar la rama Bullseye

- **Contexto**: Debian 11 en archive; 816 líneas de mantenimiento paralelo.
- **Decisión**: sin features nuevas en `bullseye/`; solo fixes críticos/seguridad, documentado en `docs/`.
- **Trade-offs**: gana presupuesto para 12/13; pierde soporte completo para Debian 11 (que ya carece de updates de seguridad).
