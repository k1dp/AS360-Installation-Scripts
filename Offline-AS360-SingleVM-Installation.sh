#!/bin/bash

set -e

# Colors for output
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

print_status() { echo -e "${GREEN}[INFO]${NC} $1"; }
print_warn()   { echo -e "${YELLOW}[WARN]${NC} $1"; }
print_error()  { echo -e "${RED}[ERROR]${NC} $1"; }

# ─────────────────────────────────────────────
# DOCKER
# ─────────────────────────────────────────────
install_docker() {
    if command -v docker &>/dev/null; then
        print_status "Docker already installed: $(docker --version)"
    else
        print_warn "Docker not found. Installing..."
        sudo apt-get update -y
        sudo apt-get install -y ca-certificates curl gnupg lsb-release

        sudo install -m 0755 -d /etc/apt/keyrings
        curl -fsSL https://download.docker.com/linux/ubuntu/gpg | \
            sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
        sudo chmod a+r /etc/apt/keyrings/docker.gpg

        echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" | \
            sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

        sudo apt-get update -y
        sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

        sudo systemctl enable --now docker
        sudo usermod -aG docker "$USER"
        print_status "Docker installed: $(docker --version)"
    fi
}

# ─────────────────────────────────────────────
# KUBECTL
# ─────────────────────────────────────────────
install_kubectl() {
    if command -v kubectl &>/dev/null; then
        print_status "kubectl already installed: $(kubectl version --client --short 2>/dev/null || kubectl version --client)"
    else
        print_warn "kubectl not found. Installing..."
        KUBECTL_VERSION=$(curl -fsSL https://dl.k8s.io/release/stable.txt)
        curl -fsSL "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
            -o /tmp/kubectl
        sudo install -o root -g root -m 0755 /tmp/kubectl /usr/local/bin/kubectl
        rm /tmp/kubectl
        print_status "kubectl installed: $(kubectl version --client --short 2>/dev/null || kubectl version --client)"
    fi
}

# ─────────────────────────────────────────────
# HELM (v4.2 or higher)
# ─────────────────────────────────────────────
REQUIRED_HELM_MAJOR=4
REQUIRED_HELM_MINOR=2

version_ge() {
    [ "$(printf '%s\n' "$1" "$2" | sort -V | head -n1)" = "$2" ]
}

install_helm() {
    NEEDS_INSTALL=false

    if command -v helm &>/dev/null; then
        CURRENT_HELM=$(helm version --short 2>/dev/null | grep -oP 'v\K[0-9]+\.[0-9]+\.[0-9]+')
        REQUIRED="${REQUIRED_HELM_MAJOR}.${REQUIRED_HELM_MINOR}.0"

        if version_ge "$CURRENT_HELM" "$REQUIRED"; then
            print_status "Helm already installed and meets version requirement: v${CURRENT_HELM}"
        else
            print_warn "Helm v${CURRENT_HELM} is below required v${REQUIRED}. Upgrading..."
            NEEDS_INSTALL=true
        fi
    else
        print_warn "Helm not found. Installing..."
        NEEDS_INSTALL=true
    fi

    if [ "$NEEDS_INSTALL" = true ]; then
        curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 \
            -o /tmp/get_helm.sh
        chmod +x /tmp/get_helm.sh
        DESIRED_VERSION="" bash /tmp/get_helm.sh
        rm /tmp/get_helm.sh
        print_status "Helm installed: $(helm version --short)"
    fi
}

# ─────────────────────────────────────────────
# WGET
# ─────────────────────────────────────────────
install_wget() {
    if command -v wget &>/dev/null; then
        print_status "wget already installed: $(wget --version | head -n1)"
    else
        print_warn "wget not found. Installing..."
        sudo apt-get update -y
        sudo apt-get install -y wget
        print_status "wget installed: $(wget --version | head -n1)"
    fi
}

# ─────────────────────────────────────────────
# FOLDER SETUP
# ─────────────────────────────────────────────
BASE_DIR="/home/ubuntu/AppScan360/aio-setup"

setup_folders() {
    echo ""
    echo "========================================"
    echo "   Folder Setup"
    echo "========================================"
    if [ -d "$BASE_DIR" ]; then
        print_status "Directory already exists: $BASE_DIR"
    else
        mkdir -p "$BASE_DIR"
        print_status "Created directory: $BASE_DIR"
    fi
}

# ─────────────────────────────────────────────
# DOWNLOAD FILES INTERACTIVELY (exactly 5)
# ─────────────────────────────────────────────
TOTAL_FILES=5

download_files() {
    echo ""
    echo "========================================"
    echo "   File Downloader (5 files)"
    echo "========================================"
    echo "Each URL will be downloaded before asking for the next."
    echo ""

    FAILED=()
    SUCCESS=()

    for i in $(seq 1 $TOTAL_FILES); do
        echo "----------------------------------------"
        echo ""

        # ── Step 1: Get a valid URL ──
        while true; do
            read -rp "  File [$i/$TOTAL_FILES] - Enter URL: " URL
            if [ -z "$URL" ]; then
                print_error "URL cannot be empty. Please enter a valid URL."
            elif [[ "$URL" =~ ^https?:// ]]; then
                break
            else
                print_error "Invalid URL. Must start with http:// or https://. Try again."
            fi
        done

        # ── Step 2: Extract filename ──
        FILENAME=$(basename "$URL" | sed 's/[?#].*//')
        FILENAME="${FILENAME:-downloaded_file_$i}"

        # ── Step 3: Check URL status code ──
        echo ""
        print_warn "Checking URL..."
        HTTP_STATUS=$(wget --server-response --spider "$URL" 2>&1 | awk '/HTTP\//{code=$2; reason=$3" "$4" "$5} END{print code, reason}' | xargs)
        STATUS_CODE=$(echo "$HTTP_STATUS" | awk '{print $1}')
        STATUS_TEXT=$(echo "$HTTP_STATUS" | cut -d' ' -f2-)

        echo "  File Name  : $FILENAME"
        echo "  Status     : $STATUS_CODE $STATUS_TEXT"
        echo ""

        # ── Step 4: Abort if not 200 ──
        if [[ "$STATUS_CODE" != "200" ]]; then
            print_error "❌ Cannot download: $FILENAME (HTTP $STATUS_CODE $STATUS_TEXT)"
            FAILED+=("$FILENAME")
            echo ""
            continue
        fi

        # ── Step 5: Duplicate check (name + file size) ──
        REMOTE_SIZE=$(wget --server-response --spider "$URL" 2>&1 | awk '/Content-Length:/{print $2}' | tail -1 | tr -d '\r')
        DO_DOWNLOAD=true

        if [ -f "$BASE_DIR/$FILENAME" ]; then
            LOCAL_SIZE=$(stat -c%s "$BASE_DIR/$FILENAME")
            echo "  ⚠️  File already exists in aio-setup!"
            echo "  Local size : ${LOCAL_SIZE} bytes"
            echo "  Remote size: ${REMOTE_SIZE:-unknown} bytes"
            echo ""

            if [ -n "$REMOTE_SIZE" ] && [ "$LOCAL_SIZE" -eq "$REMOTE_SIZE" ]; then
                print_warn "Name and size MATCH — likely the exact same file."
            else
                print_warn "Same filename but DIFFERENT size — may be a newer/different version."
            fi

            echo ""
            while true; do
                read -rp "  Overwrite '$FILENAME'? [y/n]: " CHOICE
                case "$CHOICE" in
                    y|Y)
                        print_warn "Overwriting existing file..."
                        DO_DOWNLOAD=true
                        break
                        ;;
                    n|N)
                        print_status "⏭️  Kept existing file: $FILENAME"
                        SUCCESS+=("$FILENAME (kept existing)")
                        DO_DOWNLOAD=false
                        break
                        ;;
                    *)
                        print_error "Please enter y or n."
                        ;;
                esac
            done
            echo ""
        fi

        # ── Step 6: Download ──
        if [ "$DO_DOWNLOAD" = true ]; then
            print_status "Starting download..."
            if wget --progress=bar:force -O "$BASE_DIR/$FILENAME" "$URL" 2>&1; then
                echo ""
                print_status "✅ Download complete: $FILENAME"
                SUCCESS+=("$FILENAME")
            else
                echo ""
                print_error "❌ Download failed: $FILENAME"
                rm -f "$BASE_DIR/$FILENAME"
                FAILED+=("$FILENAME")
            fi
        fi

        echo ""
    done

    # ── Summary ──
    echo "========================================"
    echo "   Download Summary"
    echo "========================================"

    if [ ${#SUCCESS[@]} -gt 0 ]; then
        print_status "Successfully handled (${#SUCCESS[@]}):"
        for F in "${SUCCESS[@]}"; do
            echo "    ✅ $F"
        done
    fi

    if [ ${#FAILED[@]} -gt 0 ]; then
        echo ""
        print_error "Failed downloads (${#FAILED[@]}):"
        for F in "${FAILED[@]}"; do
            echo "    ❌ $F"
        done
    fi

    echo "========================================"
}

# ─────────────────────────────────────────────
# EXTRA DOWNLOADS (optional, after 5 mandatory)
# ─────────────────────────────────────────────
extra_downloads() {
    echo ""
    echo "========================================"
    echo "   Additional Downloads"
    echo "========================================"

    EXTRA_SUCCESS=()
    EXTRA_FAILED=()
    EXTRA_COUNT=0

    while true; do
        read -rp "  Do you want to download an additional file? [y/n]: " ANSWER
        case "$ANSWER" in
            y|Y)
                EXTRA_COUNT=$((EXTRA_COUNT + 1))
                echo ""

                # ── Get valid URL ──
                while true; do
                    read -rp "  Extra File [$EXTRA_COUNT] - Enter URL: " URL
                    if [ -z "$URL" ]; then
                        print_error "URL cannot be empty. Please enter a valid URL."
                    elif [[ "$URL" =~ ^https?:// ]]; then
                        break
                    else
                        print_error "Invalid URL. Must start with http:// or https://. Try again."
                    fi
                done

                # ── Extract filename ──
                FILENAME=$(basename "$URL" | sed 's/[?#].*//')
                FILENAME="${FILENAME:-extra_file_$EXTRA_COUNT}"

                # ── Check URL status ──
                echo ""
                print_warn "Checking URL..."
                HTTP_STATUS=$(wget --server-response --spider "$URL" 2>&1 | awk '/HTTP\//{code=$2; reason=$3" "$4" "$5} END{print code, reason}' | xargs)
                STATUS_CODE=$(echo "$HTTP_STATUS" | awk '{print $1}')
                STATUS_TEXT=$(echo "$HTTP_STATUS" | cut -d'"'"' '"'"' -f2-)

                echo "  File Name  : $FILENAME"
                echo "  Status     : $STATUS_CODE $STATUS_TEXT"
                echo ""

                if [[ "$STATUS_CODE" != "200" ]]; then
                    print_error "❌ Cannot download: $FILENAME (HTTP $STATUS_CODE $STATUS_TEXT)"
                    EXTRA_FAILED+=("$FILENAME")
                    echo ""
                    continue
                fi

                # ── Duplicate check (name + size) ──
                REMOTE_SIZE=$(wget --server-response --spider "$URL" 2>&1 | awk '/Content-Length:/{print $2}' | tail -1 | tr -d '"'"'
'"'"')
                DO_DOWNLOAD=true

                if [ -f "$BASE_DIR/$FILENAME" ]; then
                    LOCAL_SIZE=$(stat -c%s "$BASE_DIR/$FILENAME")
                    echo "  ⚠️  File already exists in aio-setup!"
                    echo "  Local size : ${LOCAL_SIZE} bytes"
                    echo "  Remote size: ${REMOTE_SIZE:-unknown} bytes"
                    echo ""

                    if [ -n "$REMOTE_SIZE" ] && [ "$LOCAL_SIZE" -eq "$REMOTE_SIZE" ]; then
                        print_warn "Name and size MATCH — likely the exact same file."
                    else
                        print_warn "Same filename but DIFFERENT size — may be a newer/different version."
                    fi

                    echo ""
                    while true; do
                        read -rp "  Overwrite '"'"'$FILENAME'"'"'? [y/n]: " CHOICE
                        case "$CHOICE" in
                            y|Y) print_warn "Overwriting..."; DO_DOWNLOAD=true;  break ;;
                            n|N) print_status "⏭️  Kept existing: $FILENAME"; EXTRA_SUCCESS+=("$FILENAME (kept existing)"); DO_DOWNLOAD=false; break ;;
                            *)   print_error "Please enter y or n." ;;
                        esac
                    done
                    echo ""
                fi

                # ── Download ──
                if [ "$DO_DOWNLOAD" = true ]; then
                    print_status "Starting download..."
                    if wget --progress=bar:force -O "$BASE_DIR/$FILENAME" "$URL" 2>&1; then
                        echo ""
                        print_status "✅ Download complete: $FILENAME"
                        EXTRA_SUCCESS+=("$FILENAME")
                    else
                        echo ""
                        print_error "❌ Download failed: $FILENAME"
                        rm -f "$BASE_DIR/$FILENAME"
                        EXTRA_FAILED+=("$FILENAME")
                    fi
                fi

                echo ""
                ;;
            n|N)
                print_status "No more additional downloads."
                break
                ;;
            *)
                print_error "Please enter y or n."
                ;;
        esac
    done

    # ── Extra downloads summary ──
    if [ $EXTRA_COUNT -gt 0 ]; then
        echo ""
        echo "========================================"
        echo "   Additional Downloads Summary"
        echo "========================================"
        if [ ${#EXTRA_SUCCESS[@]} -gt 0 ]; then
            print_status "Successfully handled (${#EXTRA_SUCCESS[@]}):"
            for F in "${EXTRA_SUCCESS[@]}"; do
                echo "    ✅ $F"
            done
        fi
        if [ ${#EXTRA_FAILED[@]} -gt 0 ]; then
            echo ""
            print_error "Failed (${#EXTRA_FAILED[@]}):"
            for F in "${EXTRA_FAILED[@]}"; do
                echo "    ❌ $F"
            done
        fi
        echo "========================================"
    fi
}

# ─────────────────────────────────────────────
# MAIN
# ─────────────────────────────────────────────
echo "========================================"
echo "   Tool Installation Check - Ubuntu"
echo "========================================"

install_docker
install_kubectl
install_helm
install_wget

echo ""
echo "========================================"
print_status "All tools are ready!"
echo "========================================"

setup_folders
download_files
extra_downloads