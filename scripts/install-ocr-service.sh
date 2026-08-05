#!/usr/bin/env bash
# Activa un modo estricto de ejecución.
set -euo pipefail

SERVICE_NAME="ocr-server"
API_SERVICE_NAME="ocr-server-api"
CLI_COMMAND_NAME="ocr-server"

# Obtiene la ruta absoluta de la carpeta donde está ubicado el script.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# La raíz del proyecto es la carpeta padre de scripts/.
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

DAEMON_PATH="$ROOT_DIR/bin/daemon/OcrServer.Daemon"
CLI_PATH="$ROOT_DIR/bin/cli/OcrServer.Cli"
API_PATH="$ROOT_DIR/bin/api/OcrServer.Api"

# Define dónde se creará el archivo de servicio de systemd.
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
API_SERVICE_FILE="/etc/systemd/system/${API_SERVICE_NAME}.service"

# Define dónde se guardarán las variables de entorno del servicio.
ENV_FILE="/etc/${SERVICE_NAME}.env"

# Comando global del CLI.
CLI_COMMAND_PATH="/usr/local/bin/${CLI_COMMAND_NAME}"

# Archivo de autocompletado de Bash.
BASH_COMPLETION_FILE="/etc/bash_completion.d/${CLI_COMMAND_NAME}"

# Esta función muestra cómo debe ejecutarse el script.
show_usage() {
    cat <<EOF
Uso:

  sudo $0 --llama-path /ruta/a/llama-server-o-su-carpeta \
          --python-path /ruta/a/python-o-su-carpeta-bin \
          [--api-url http://0.0.0.0:5080]

EOF
}

LLAMA_PATH=""
PYTHON_PATH=""
API_URL="http://0.0.0.0:5080"

# Procesa todos los argumentos entregados al script.
while [[ $# -gt 0 ]]; do
    case "$1" in
        --llama-path)
            if [[ $# -lt 2 ]]; then
                echo "Falta el valor de --llama-path."
                show_usage
                exit 1
            fi

            LLAMA_PATH="$2"
            shift 2
            ;;

        --python-path)
            if [[ $# -lt 2 ]]; then
                echo "Falta el valor de --python-path."
                show_usage
                exit 1
            fi

            PYTHON_PATH="$2"
            shift 2
            ;;

        --api-url)
            if [[ $# -lt 2 ]]; then
                echo "Falta el valor de --api-url."
                show_usage
                exit 1
            fi

            API_URL="$2"
            shift 2
            ;;

        -h|--help)
            show_usage
            exit 0
            ;;

        *)
            echo "Argumento desconocido: $1"
            show_usage
            exit 1
            ;;
    esac
done

# Comprueba si el usuario actual es root.
if [[ $EUID -ne 0 ]]; then
    echo "Este script debe ejecutarse con sudo."
    echo
    show_usage
    exit 1
fi

# Verifica si LLAMA_PATH está vacío.
if [[ -z "$LLAMA_PATH" ]]; then
    echo "Debes indicar la ruta de llama-server mediante --llama-path."
    echo
    show_usage
    exit 1
fi

# Comprueba si no se entregó la ruta del entorno Python.
if [[ -z "$PYTHON_PATH" ]]; then
    echo "Debes indicar el Python del entorno virtual mediante --python-path."
    echo
    show_usage
    exit 1
fi

# Normaliza las rutas ingresadas.
LLAMA_PATH="$(readlink -f "$LLAMA_PATH")"
PYTHON_PATH="$(readlink -f "$PYTHON_PATH")"

# Si se entregó la carpeta que contiene llama-server,
# agrega automáticamente el nombre del ejecutable.
if [[ -d "$LLAMA_PATH" ]]; then
    LLAMA_PATH="$LLAMA_PATH/llama-server"
fi

# Si se entregó la carpeta bin del entorno virtual,
# agrega automáticamente el nombre del intérprete.
if [[ -d "$PYTHON_PATH" ]]; then
    PYTHON_PATH="$PYTHON_PATH/python"
fi

# Usa SUDO_USER; si no existe o está vacío, usa root.
RUN_USER="${SUDO_USER:-root}"

# Obtiene el grupo principal del usuario.
RUN_GROUP="$(id -gn "$RUN_USER")"

# Busca pdftoppm en el PATH.
# Si no existe, el script continúa.
PDFTOPPM_PATH_VALUE="$(command -v pdftoppm || true)"

# Verificaciones críticas del daemon.
if [[ ! -f "$DAEMON_PATH" ]]; then
    echo "No se encontró el daemon:"
    echo "  $DAEMON_PATH"
    exit 1
fi

if [[ ! -x "$DAEMON_PATH" ]]; then
    chmod +x "$DAEMON_PATH"
fi

# Verificaciones críticas del CLI.
if [[ ! -f "$CLI_PATH" ]]; then
    echo "No se encontró el CLI:"
    echo "  $CLI_PATH"
    exit 1
fi

if [[ ! -x "$CLI_PATH" ]]; then
    chmod +x "$CLI_PATH"
fi

# Verificaciones críticas de la API REST.
if [[ ! -f "$API_PATH" ]]; then
    echo "No se encontró la API REST:"
    echo "  $API_PATH"
    exit 1
fi

if [[ ! -x "$API_PATH" ]]; then
    chmod +x "$API_PATH"
fi

# Verificaciones de llama-server.
if [[ ! -f "$LLAMA_PATH" ]]; then
    echo "No se encontró llama-server:"
    echo "  $LLAMA_PATH"
    exit 1
fi

if [[ ! -x "$LLAMA_PATH" ]]; then
    echo "llama-server no tiene permisos de ejecución. Se agregarán."
    chmod +x "$LLAMA_PATH"
fi

# Verificaciones del entorno Python.
if [[ ! -f "$PYTHON_PATH" ]]; then
    echo "No se encontró el intérprete Python:"
    echo "  $PYTHON_PATH"
    exit 1
fi

if [[ ! -x "$PYTHON_PATH" ]]; then
    echo "El intérprete Python no tiene permisos de ejecución:"
    echo "  $PYTHON_PATH"
    exit 1
fi

# Confirma que el entorno virtual contiene PaddleOCRVL.
if ! "$PYTHON_PATH" -c "from paddleocr import PaddleOCRVL" >/dev/null 2>&1; then
    echo "El entorno Python indicado no puede importar PaddleOCRVL:"
    echo "  $PYTHON_PATH"
    exit 1
fi

# Crea las carpetas de ejecución.
mkdir -p \
    "$ROOT_DIR/logs" \
    "$ROOT_DIR/outputs" \
    "$ROOT_DIR/upload" \
    "$ROOT_DIR/run"

# Permite que el usuario del servicio escriba en estas carpetas.
chown -R "$RUN_USER:$RUN_GROUP" \
    "$ROOT_DIR/logs" \
    "$ROOT_DIR/outputs" \
    "$ROOT_DIR/upload" \
    "$ROOT_DIR/run"

# Crea el archivo de variables de entorno compartido
# por el daemon, el CLI y la API REST.
cat > "$ENV_FILE" <<EOF
OCR_SERVER_ROOT=$ROOT_DIR
OCR_SERVER_PYTHON_PATH=$PYTHON_PATH
LLAMA_SERVER_PATH=$LLAMA_PATH
OCR_SERVER_REQUEST_TIMEOUT_SECONDS=400
OCR_SERVER_STARTUP_TIMEOUT_SECONDS=120
OCR_SERVER_PIPELINE_STARTUP_TIMEOUT_SECONDS=300
OCR_SERVER_STOP_TIMEOUT_SECONDS=10
OCR_SERVER_PDF_DPI=150
OCR_SERVER_DAEMON_LOG_BYTES=20971520
OCR_SERVER_MODEL_LOG_BYTES=104857600
OCR_SERVER_CLEANUP_RETENTION_HOURS=168
OCR_SERVER_API_URL=$API_URL
EOF

# Incluye pdftoppm solo si fue encontrado.
if [[ -n "$PDFTOPPM_PATH_VALUE" ]]; then
    echo "PDFTOPPM_PATH=$PDFTOPPM_PATH_VALUE" >> "$ENV_FILE"
fi

chmod 0644 "$ENV_FILE"

# Crea el archivo service de systemd.
cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=OCR Server Daemon
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$RUN_USER
Group=$RUN_GROUP
WorkingDirectory=$ROOT_DIR
EnvironmentFile=$ENV_FILE
ExecStart=$DAEMON_PATH
Restart=on-failure
RestartSec=5
TimeoutStopSec=20
KillSignal=SIGTERM
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

chmod 0644 "$SERVICE_FILE"

# Crea el servicio de la API REST. La API depende del daemon y reutiliza
# su Unix socket; no inicia modelos ni pipelines por separado.
cat > "$API_SERVICE_FILE" <<EOF
[Unit]
Description=OCR Server REST API
After=network-online.target ${SERVICE_NAME}.service
Wants=network-online.target
Requires=${SERVICE_NAME}.service

[Service]
Type=simple
User=$RUN_USER
Group=$RUN_GROUP
WorkingDirectory=$ROOT_DIR
EnvironmentFile=$ENV_FILE
ExecStart=$API_PATH
Restart=on-failure
RestartSec=5
TimeoutStopSec=20
KillSignal=SIGTERM
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

chmod 0644 "$API_SERVICE_FILE"

# Crea el comando global del CLI.
#
# Este archivo funciona como wrapper:
# 1. carga las mismas variables del daemon;
# 2. ejecuta el CLI real;
# 3. reenvía todos los argumentos recibidos.
mkdir -p "$(dirname "$CLI_COMMAND_PATH")"

cat > "$CLI_COMMAND_PATH" <<EOF
#!/usr/bin/env bash
set -euo pipefail

ENV_FILE="$ENV_FILE"
CLI_PATH="$CLI_PATH"

if [[ ! -f "\$ENV_FILE" ]]; then
    echo "No se encontró el archivo de entorno:"
    echo "  \$ENV_FILE"
    exit 1
fi

if [[ ! -x "\$CLI_PATH" ]]; then
    echo "No se encontró el ejecutable del CLI:"
    echo "  \$CLI_PATH"
    exit 1
fi

# Exporta automáticamente todas las variables cargadas mediante source.
set -a
source "\$ENV_FILE"
set +a

# Reemplaza el wrapper por el proceso real del CLI
# y reenvía todos los argumentos recibidos.
exec "\$CLI_PATH" "\$@"
EOF

chmod 0755 "$CLI_COMMAND_PATH"

# Instala el autocompletado de Bash para el comando global.
# Permite completar:
# - nombres de comandos;
# - nombres de modelos;
# - rutas de imágenes y PDF;
# - la opción global --json y la opción -o.
mkdir -p "$(dirname "$BASH_COMPLETION_FILE")"

cat > "$BASH_COMPLETION_FILE" <<'EOF'
_ocr_server_completion() {
    local current previous command root_dir env_file
    local commands global_options model_commands

    current="${COMP_WORDS[COMP_CWORD]}"
    previous="${COMP_WORDS[COMP_CWORD - 1]}"

    commands="status status-llama bring-up bring-down change-model log-daemon log-server list-models reload-config process-image process-pdf help"
    global_options="--json --help -h"
    model_commands="bring-up change-model log-server"

    env_file="/etc/ocr-server.env"
    root_dir=""

    # Lee OCR_SERVER_ROOT sin ejecutar el archivo completo como script.
    if [[ -r "$env_file" ]]; then
        root_dir="$(sed -n 's/^OCR_SERVER_ROOT=//p' "$env_file" | head -n 1)"
    fi

    # Completa el primer argumento con los comandos disponibles.
    if (( COMP_CWORD == 1 )); then
        COMPREPLY=( $(compgen -W "$commands $global_options" -- "$current") )
        return
    fi

    # Detecta el comando principal, ignorando opciones globales.
    command=""
    local word
    for word in "${COMP_WORDS[@]:1}"; do
        case "$word" in
            --json|--help|-h)
                ;;
            *)
                command="$word"
                break
                ;;
        esac
    done

    # Completa nombres de modelos leyendo model-name desde configuration.json.
    if [[ " $model_commands " == *" $command "* ]] && (( COMP_CWORD == 2 )); then
        local models=""

        if [[ -n "$root_dir" && -d "$root_dir/models" ]]; then
            models="$(
                find "$root_dir/models" -mindepth 2 -maxdepth 2 \
                    -type f -name configuration.json -print0 2>/dev/null |
                xargs -0 -r sed -n 's/.*"model-name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
                sort -u
            )"
        fi

        COMPREPLY=( $(compgen -W "$models" -- "$current") )
        return
    fi

    # process-image y process-pdf reciben rutas de archivo.
    if [[ "$command" == "process-image" || "$command" == "process-pdf" ]]; then
        if [[ "$previous" == "-o" ]]; then
            compopt -o filenames
            COMPREPLY=( $(compgen -f -- "$current") )
            return
        fi

        if [[ "$current" == -* ]]; then
            COMPREPLY=( $(compgen -W "-o --json" -- "$current") )
            return
        fi

        compopt -o filenames
        COMPREPLY=( $(compgen -f -- "$current") )
        return
    fi

    # log-daemon acepta una cantidad de líneas; no propone valores fijos.
    if [[ "$command" == "log-daemon" ]]; then
        COMPREPLY=( $(compgen -W "--json" -- "$current") )
        return
    fi

    # Para el resto de comandos, ofrece opciones globales.
    COMPREPLY=( $(compgen -W "$global_options" -- "$current") )
}

complete -F _ocr_server_completion ocr-server
EOF

chmod 0644 "$BASH_COMPLETION_FILE"

# Recarga systemd para que lea el nuevo archivo de servicio.
systemctl daemon-reload

# Habilita ambos servicios durante el inicio del sistema.
systemctl enable "$SERVICE_NAME"
systemctl enable "$API_SERVICE_NAME"

# Reinicia primero el daemon y después la API REST.
systemctl restart "$SERVICE_NAME"
systemctl restart "$API_SERVICE_NAME"

echo
echo "Instalación completada correctamente."
echo
echo "Daemon:"
echo "  Nombre:         $SERVICE_NAME"
echo "  Usuario:        $RUN_USER"
echo "  Raíz:           $ROOT_DIR"
echo "  llama-server:   $LLAMA_PATH"
echo "  Python:         $PYTHON_PATH"
echo
echo "API REST:"
echo "  Nombre:         $API_SERVICE_NAME"
echo "  Ejecutable:     $API_PATH"
echo "  URL:            $API_URL"
echo
echo "CLI:"
echo "  Ejecutable:     $CLI_PATH"
echo "  Comando global: $CLI_COMMAND_PATH"
echo "  Autocompletado:  $BASH_COMPLETION_FILE"
echo

systemctl --no-pager --full status "$SERVICE_NAME" || true
systemctl --no-pager --full status "$API_SERVICE_NAME" || true

echo
echo "Comandos útiles:"
echo "  sudo systemctl status $SERVICE_NAME"
echo "  sudo systemctl restart $SERVICE_NAME"
echo "  sudo systemctl stop $SERVICE_NAME"
echo "  sudo journalctl -u $SERVICE_NAME -f"
echo "  sudo systemctl status $API_SERVICE_NAME"
echo "  sudo systemctl restart $API_SERVICE_NAME"
echo "  sudo journalctl -u $API_SERVICE_NAME -f"
echo
echo "CLI:"
echo "  $CLI_COMMAND_NAME status"
echo "  $CLI_COMMAND_NAME change-model NOMBRE_MODELO"
echo "  $CLI_COMMAND_NAME bring-down"
echo "  $CLI_COMMAND_NAME list-models"
echo
echo "Para activar el autocompletado en la terminal actual:"
echo "  source $BASH_COMPLETION_FILE"
echo