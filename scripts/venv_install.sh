#!/usr/bin/env bash

# Finaliza cuando:
# - un comando devuelve error;
# - se utiliza una variable no definida;
# - falla un comando dentro de una tubería.
set -Eeuo pipefail

# ---------------------------------------------------------------------------
# Funciones generales
# ---------------------------------------------------------------------------

show_usage() {
    cat <<EOF
Uso:
  $0 cpu
  $0 gpu

Opciones:
  cpu    Instala PaddlePaddle 3.2.1 para CPU x64.
  gpu    Instala PaddlePaddle GPU 3.2.1 para NVIDIA CUDA 12.6.

Ejemplos:
  $0 cpu
  $0 gpu
EOF
}

fail() {
    printf '\n[ERROR] %s\n' "$*" >&2
    exit 1
}

handle_unexpected_error() {
    local exit_code="$1"
    local line_number="$2"
    local command="$3"

    printf '\n[ERROR] La instalación no pudo completarse.\n' >&2
    printf '[ERROR] Línea: %s\n' "${line_number}" >&2
    printf '[ERROR] Comando: %s\n' "${command}" >&2
    printf '[ERROR] Código de salida: %s\n' "${exit_code}" >&2

    exit "${exit_code}"
}

trap 'handle_unexpected_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

# ---------------------------------------------------------------------------
# Lectura del argumento
# ---------------------------------------------------------------------------

# El script requiere exactamente un argumento.
if [[ "$#" -ne 1 ]]; then
    show_usage
    exit 2
fi

# Convierte el argumento a minúsculas.
INSTALL_TYPE="${1,,}"

case "${INSTALL_TYPE}" in
    cpu|--cpu)
        INSTALL_TYPE="cpu"
        PADDLE_PACKAGE="paddlepaddle==3.2.1"
        PADDLE_INDEX_URL="https://www.paddlepaddle.org.cn/packages/stable/cpu/"
        ;;

    gpu|--gpu|cuda|cu126)
        INSTALL_TYPE="gpu"
        PADDLE_PACKAGE="paddlepaddle-gpu==3.2.1"
        PADDLE_INDEX_URL="https://www.paddlepaddle.org.cn/packages/stable/cu126/"
        ;;

    -h|--help)
        show_usage
        exit 0
        ;;

    *)
        show_usage
        fail "Opción no válida: ${1}. Utiliza cpu o gpu."
        ;;
esac

# Los repositorios proporcionados corresponden a sistemas Linux x86-64.
SYSTEM_ARCH="$(uname -m)"

if [[ "${SYSTEM_ARCH}" != "x86_64" ]]; then
    fail "Arquitectura no compatible: ${SYSTEM_ARCH}. Se requiere x86_64."
fi

# ---------------------------------------------------------------------------
# Definición de rutas
# ---------------------------------------------------------------------------

# Obtiene la ruta absoluta de la carpeta donde se encuentra este script.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# Obtiene la carpeta padre de la carpeta del script.
PARENT_DIR="$(dirname -- "${SCRIPT_DIR}")"

# El entorno virtual se crea en la carpeta padre.
VENV_DIR="${PARENT_DIR}/.venv_paddle"

printf '[INFO] Tipo de instalación : %s\n' "${INSTALL_TYPE}"
printf '[INFO] Arquitectura        : %s\n' "${SYSTEM_ARCH}"
printf '[INFO] Carpeta del script  : %s\n' "${SCRIPT_DIR}"
printf '[INFO] Entorno virtual     : %s\n' "${VENV_DIR}"

# ---------------------------------------------------------------------------
# Configuración de permisos administrativos
# ---------------------------------------------------------------------------

# Si el script se ejecuta como root, apt-get se usa directamente.
# En caso contrario, se utilizará sudo cuando sea necesario.
if [[ "${EUID}" -eq 0 ]]; then
    APT_COMMAND=(apt-get)
elif command -v sudo >/dev/null 2>&1; then
    APT_COMMAND=(sudo apt-get)
else
    APT_COMMAND=()
fi

# Evita que APT solicite respuestas interactivas.
export DEBIAN_FRONTEND=noninteractive

# Se utiliza para no ejecutar apt-get update más de una vez.
APT_UPDATED=false

apt_update_once() {
    if [[ "${APT_UPDATED}" == false ]]; then
        [[ "${#APT_COMMAND[@]}" -gt 0 ]] ||
            fail "Se requieren permisos administrativos y sudo no está disponible."

        printf '[INFO] Actualizando el índice de paquetes...\n'
        "${APT_COMMAND[@]}" update
        APT_UPDATED=true
    fi
}

# ---------------------------------------------------------------------------
# Búsqueda de Python 3.9 a 3.13
# ---------------------------------------------------------------------------

PYTHON_BIN=""
PYTHON_VERSION=""
PYTHON_MAJOR=""
PYTHON_MINOR=""

# Primero se revisa el Python predeterminado. Después se buscan versiones
# específicas desde Python 3.13 hasta Python 3.9.
for candidate in \
    python3 \
    python \
    python3.13 \
    python3.12 \
    python3.11 \
    python3.10 \
    python3.9
do
    # Omite el candidato si el comando no existe.
    command -v "${candidate}" >/dev/null 2>&1 || continue

    # Ejemplo de salida:
    # Python 3.12.3
    version_output="$("${candidate}" --version 2>&1)"

    # Extrae la versión mayor y menor.
    if [[ "${version_output}" =~ ^Python[[:space:]]+([0-9]+)\.([0-9]+) ]]; then
        candidate_major="${BASH_REMATCH[1]}"
        candidate_minor="${BASH_REMATCH[2]}"

        # Solo acepta Python 3.9, 3.10, 3.11, 3.12 o 3.13.
        if [[ "${candidate_major}" -eq 3 ]] &&
           (( candidate_minor >= 9 && candidate_minor <= 13 )); then

            PYTHON_BIN="$(readlink -f "$(command -v "${candidate}")")"
            PYTHON_VERSION="${version_output#Python }"
            PYTHON_MAJOR="${candidate_major}"
            PYTHON_MINOR="${candidate_minor}"

            break
        fi
    fi
done

# ---------------------------------------------------------------------------
# Instalación de Python 3.9 si no existe una versión compatible
# ---------------------------------------------------------------------------

if [[ -z "${PYTHON_BIN}" ]]; then
    printf '[INFO] No se encontró Python entre las versiones 3.9 y 3.13.\n'
    printf '[INFO] Se intentará instalar Python 3.9.\n'

    apt_update_once

    if ! "${APT_COMMAND[@]}" install -y \
        python3.9 \
        python3.9-venv
    then
        fail "No fue posible instalar Python 3.9. Los repositorios configurados no contienen python3.9 o python3.9-venv."
    fi

    # Obtiene la ruta del binario instalado.
    PYTHON_BIN="$(command -v python3.9 || true)"

    [[ -n "${PYTHON_BIN}" ]] ||
        fail "Python 3.9 fue instalado, pero no se encontró su binario."

    PYTHON_BIN="$(readlink -f "${PYTHON_BIN}")"

    # Comprueba nuevamente la versión mediante python --version.
    version_output="$("${PYTHON_BIN}" --version 2>&1)"

    if [[ ! "${version_output}" =~ ^Python[[:space:]]+3\.9 ]]; then
        fail "El binario ${PYTHON_BIN} no corresponde a Python 3.9."
    fi

    PYTHON_VERSION="${version_output#Python }"
    PYTHON_MAJOR=3
    PYTHON_MINOR=9
fi

printf '[OK] Python compatible encontrado.\n'
printf '[INFO] Binario de Python   : %s\n' "${PYTHON_BIN}"
printf '[INFO] Versión de Python   : %s\n' "${PYTHON_VERSION}"

# ---------------------------------------------------------------------------
# Comprobación de venv
# ---------------------------------------------------------------------------

# Para verificar venv de forma real se intenta crear un entorno temporal.
TEMP_DIR="$(mktemp -d)"

if "${PYTHON_BIN}" -m venv "${TEMP_DIR}/test-venv" >/dev/null 2>&1; then
    rm -rf -- "${TEMP_DIR}"
    printf '[OK] El módulo venv está disponible.\n'
else
    rm -rf -- "${TEMP_DIR}"

    printf '[INFO] El módulo venv no está disponible.\n'

    apt_update_once

    # Construye el nombre del paquete correspondiente a la versión encontrada.
    # Por ejemplo: python3.12-venv.
    VENV_PACKAGE="python${PYTHON_MAJOR}.${PYTHON_MINOR}-venv"

    if ! "${APT_COMMAND[@]}" install -y "${VENV_PACKAGE}"; then
        printf '[AVISO] No se encontró %s.\n' "${VENV_PACKAGE}"
        printf '[INFO] Se intentará instalar python3-venv.\n'

        if ! "${APT_COMMAND[@]}" install -y python3-venv; then
            fail "No fue posible instalar venv para Python ${PYTHON_VERSION}."
        fi
    fi

    # Comprueba que venv funcione después de instalarlo.
    TEMP_DIR="$(mktemp -d)"

    if ! "${PYTHON_BIN}" -m venv "${TEMP_DIR}/test-venv" >/dev/null 2>&1; then
        rm -rf -- "${TEMP_DIR}"
        fail "venv continúa sin funcionar después de instalar el paquete correspondiente."
    fi

    rm -rf -- "${TEMP_DIR}"
    printf '[OK] El módulo venv fue instalado correctamente.\n'
fi

# ---------------------------------------------------------------------------
# Creación del entorno virtual
# ---------------------------------------------------------------------------

# Evita sobrescribir un archivo que tenga el mismo nombre del entorno.
if [[ -e "${VENV_DIR}" && ! -d "${VENV_DIR}" ]]; then
    fail "${VENV_DIR} existe, pero no es un directorio."
fi

if [[ -d "${VENV_DIR}" ]]; then
    printf '[INFO] Se reemplazará el entorno virtual existente.\n'
fi

printf '[INFO] Creando el entorno virtual...\n'

if ! "${PYTHON_BIN}" -m venv --clear "${VENV_DIR}"; then
    fail "No fue posible crear el entorno virtual en ${VENV_DIR}."
fi

[[ -x "${VENV_DIR}/bin/python" ]] ||
    fail "El entorno virtual fue creado de forma incompleta."

printf '[OK] Entorno virtual creado correctamente.\n'

# ---------------------------------------------------------------------------
# Activación del entorno virtual
# ---------------------------------------------------------------------------

# La activación solo afecta al proceso actual del script.
# shellcheck disable=SC1091
source "${VENV_DIR}/bin/activate"

printf '[INFO] Entorno virtual activado.\n'
printf '[INFO] Python activo: %s\n' "$(python --version 2>&1)"

# ---------------------------------------------------------------------------
# Actualización de herramientas Python
# ---------------------------------------------------------------------------

printf '[INFO] Actualizando pip, setuptools y wheel...\n'

if ! python -m pip install --upgrade \
    pip \
    setuptools \
    wheel
then
    fail "No fue posible actualizar pip, setuptools y wheel."
fi

# ---------------------------------------------------------------------------
# Instalación de PaddlePaddle
# ---------------------------------------------------------------------------

printf '[INFO] Instalando %s...\n' "${PADDLE_PACKAGE}"
printf '[INFO] Repositorio: %s\n' "${PADDLE_INDEX_URL}"

if ! python -m pip install \
    "${PADDLE_PACKAGE}" \
    --index-url "${PADDLE_INDEX_URL}"
then
    if [[ "${INSTALL_TYPE}" == "gpu" ]]; then
        fail "No fue posible instalar PaddlePaddle GPU 3.2.1 para CUDA 12.6. Comprueba la conexión, la versión de Python y la disponibilidad de un wheel compatible."
    else
        fail "No fue posible instalar PaddlePaddle CPU 3.2.1. Comprueba la conexión, la versión de Python y la disponibilidad de un wheel compatible."
    fi
fi

printf '[OK] PaddlePaddle instalado correctamente.\n'

# ---------------------------------------------------------------------------
# Instalación de PaddleOCR
# ---------------------------------------------------------------------------

printf '[INFO] Instalando PaddleOCR con doc-parser...\n'

if ! python -m pip install --upgrade "paddleocr[doc-parser]"; then
    fail "PaddlePaddle fue instalado, pero falló la instalación de paddleocr[doc-parser]."
fi

printf '[OK] PaddleOCR instalado correctamente.\n'

# ---------------------------------------------------------------------------
# Validación final
# ---------------------------------------------------------------------------

printf '[INFO] Comprobando dependencias instaladas...\n'

if ! python -m pip check; then
    fail "La instalación finalizó, pero existen dependencias ausentes o incompatibles."
fi

# Comprueba que ambos módulos puedan importarse.
if ! python - <<'PYTHON_CHECK'
import paddle
import paddleocr

print(f"PaddlePaddle: {paddle.__version__}")
print("PaddleOCR: importación correcta")
PYTHON_CHECK
then
    fail "Los paquetes fueron instalados, pero Python no pudo importar PaddlePaddle o PaddleOCR."
fi

deactivate

# ---------------------------------------------------------------------------
# Resultado
# ---------------------------------------------------------------------------

printf '\n'
printf '[OK] Instalación completada correctamente.\n'
printf '\n'
printf 'Tipo             : %s\n' "${INSTALL_TYPE}"
printf 'Paquete Paddle   : %s\n' "${PADDLE_PACKAGE}"
printf 'Python utilizado : %s\n' "${PYTHON_BIN}"
printf 'Versión Python   : %s\n' "${PYTHON_VERSION}"
printf 'Entorno virtual  : %s\n' "${VENV_DIR}"
printf '\n'
printf 'Para activar el entorno manualmente:\n'
printf 'source "%s/bin/activate"\n' "${VENV_DIR}"
