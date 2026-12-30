#!/bin/bash
set +e
LOGFILE="/home/ubuntu/user-data.log"
exec > >(tee -a "$LOGFILE") 2>&1
echo "[INFO] Starting user data setup at $(date)"

add-apt-repository -y ppa:deadsnakes/ppa > /dev/null 2>&1
# apt update > /dev/null 2>&1
# apt install -y curl git zsh unzip xclip xsel tmux rename nfs-common tree aria2 btop jq unrar gdebi timg > /dev/null 2>&1

# multiple python versions

PACKAGES=(curl git zsh unzip xclip xsel tmux rename nfs-common tree aria2 btop jq unrar gdebi timg)
PYT_PACKAGES=()
if {
    NATIVE_PYTHON=$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")') &&
    echo "Native Ubuntu Python: $NATIVE_PYTHON" &&
    for VERSION in 3.12 3.13 3.14 3.15; do
        if [[ "$VERSION" == "$NATIVE_PYTHON" ]]; then
            echo "[SKIP] Python $VERSION (native system Python)"
            continue
        fi
        PYT_PACKAGES+=("python${VERSION}" "python${VERSION}-dev")
    done &&
    apt-get install -y "${PACKAGES[@]}" "${PYT_PACKAGES[@]}" > /dev/null 2>&1
}; then
    echo "[PASS] Python versions installed: ${PYT_PACKAGES[*]}"
else
    echo "[FAIL] Python installation"
fi


# ssh.sh
if sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O ssh.sh https://raw.githubusercontent.com/mmg10/cfg/main/ssh.sh && bash ssh.sh && rm -rf ssh.sh'; then
    echo "[PASS] ssh.sh"
else
    echo "[FAIL] ssh.sh"
fi

# 01_zsh.sh
if sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O 01_zsh.sh https://raw.githubusercontent.com/mmg10/cfg/main/01_zsh.sh && bash 01_zsh.sh && rm -f 01_zsh.sh'; then
    echo "[PASS] 01_zsh.sh"
else
    echo "[FAIL] 01_zsh.sh"
fi


# ---- NVMe setup service (append to EC2 user data; runs as root) ----
cat > /usr/local/bin/nvme-setup.sh <<'NVME_EOF'
#!/usr/bin/env bash
set -u
TARGET_USER=ubuntu
TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
FAILED=0

# step "description" command args...  -> logs PASSED/FAILED to the journal
step() {
    local desc="$1"; shift
    if "$@"; then
        echo "PASSED: $desc"
    else
        echo "FAILED: $desc (exit $?)"
        FAILED=1
    fi
}

# link_safe src dest -> create symlink unless dest is a real file/dir
link_safe() {
    if [ -e "$2" ] && [ ! -L "$2" ]; then
        echo "dest $2 exists and is not a symlink" >&2
        return 1
    fi
    ln -sfn "$1" "$2"
}


# setup_minikube_cache -> create nvme/.minikube owned by TARGET_USER, link it to ~/.minikube
setup_minikube_cache() {
    local dir=/opt/dlami/nvme/.minikube
    install -d -m 755 -o "$TARGET_USER" -g "$TARGET_USER" "$dir" || return 1
    link_safe "$dir" "$TARGET_HOME/.minikube" || return 1
    chown -h "$TARGET_USER":"$TARGET_USER" "$TARGET_HOME/.minikube"
}

# install_token -> copy ~/.hftoken to the HF cache with owner and mode set atomically
install_token() {
    install -m 600 -o "$TARGET_USER" -g "$TARGET_USER" \
        "$TARGET_HOME/.hftoken" "$TARGET_HOME/.cache/huggingface/token"
}

# mount_instance_store -> mount the first unmounted instance-store disk at /opt/dlami/nvme
# (formats it with XFS only if it has no signature at all)
mount_instance_store() {
    local mp=/opt/dlami/nvme disk
    mountpoint -q "$mp" && return 0
    for disk in $(lsblk -dpno NAME | sort -V); do
        [[ "$(lsblk -dno MODEL "$disk")" == *"Instance Storage"* ]] || continue
        # skip if the disk or any child is mounted
        lsblk -nro MOUNTPOINT "$disk" | grep -q . && continue
        if [ -z "$(blkid -p "$disk")" ]; then
            mkfs.xfs -f "$disk" || return 1
        fi
        mkdir -p "$mp" && mount "$disk" "$mp"
        return
    done
}

step "mount instance store" mount_instance_store

if mountpoint -q /opt/dlami/nvme; then
    echo "/opt/dlami/nvme is mounted, running NVMe setup"
    step "chown/chmod nvme"          bash -c 'chown -R "$0:$0" /opt/dlami/nvme && chmod -R u+rwX /opt/dlami/nvme' "$TARGET_USER"
    step "mkdir nvme/ven/cache"      mkdir -p /opt/dlami/nvme/ven/cache
    step "link ~/ven"                link_safe /opt/dlami/nvme/ven "$TARGET_HOME/ven"
    [ -d /opt/pytorch ] && step "link ~/ven/pytorch" link_safe /opt/pytorch "$TARGET_HOME/ven/pytorch"
    step "mkdir nvme/tmp"            install -d -m 1777 /opt/dlami/nvme/tmp
    step "mkdir nvme/huggingface"    mkdir -p /opt/dlami/nvme/huggingface
    step "link ~/.cache/huggingface" link_safe /opt/dlami/nvme/huggingface "$TARGET_HOME/.cache/huggingface"
    step "mkdir containerd/root"     mkdir -p /opt/dlami/nvme/containerd/root
    step "mkdir containerd/state"    mkdir -p /opt/dlami/nvme/containerd/state
    step "chown nvme dirs"           chown -R "$TARGET_USER":"$TARGET_USER" /opt/dlami/nvme/ven /opt/dlami/nvme/huggingface
    step "chown symlinks"            chown -h "$TARGET_USER":"$TARGET_USER" "$TARGET_HOME/ven" "$TARGET_HOME/.cache/huggingface"
    step "minikube cache"            setup_minikube_cache
    step "hf login"                  install_token
else
    echo "SKIPPED: /opt/dlami/nvme is not a mount point"
fi

if [ "$FAILED" -eq 0 ]; then
    echo "RESULT: all steps passed"
    exit 0
else
    echo "RESULT: one or more steps failed"
    exit 1
fi
NVME_EOF
chmod 755 /usr/local/bin/nvme-setup.sh

cat > /etc/systemd/system/nvme-setup.service <<'UNIT_EOF'
[Unit]
Description=Set up NVMe directories and symlinks at boot
RequiresMountsFor=/opt/dlami/nvme
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/nvme-setup.sh

[Install]
WantedBy=multi-user.target
UNIT_EOF

systemctl daemon-reload
systemctl enable --now nvme-setup.service \
    && echo "PASSED: nvme-setup.service ran" \
    || echo "FAILED: nvme-setup.service (see: journalctl -u nvme-setup.service)"
# ---- end NVMe setup service ----


# 04_docker.sh; needs nvme mounted for both cpu and gpu
if sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O 04_docker.sh https://raw.githubusercontent.com/mmg10/cfg/main/04_docker.sh && bash 04_docker.sh && rm -f 04_docker.sh'; then
    echo "[PASS] 04_docker.sh"
else
    echo "[FAIL] 04_docker.sh"
fi


# check HF login
sudo -u ubuntu -H /home/ubuntu/.local/bin/uvx --from huggingface_hub hf auth whoami

sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O minikube_k8s.sh https://raw.githubusercontent.com/mmg10/cfg/main/minikube_k8s.sh && chmod +x minikube_k8s.sh'
sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O k8s_tools.sh https://raw.githubusercontent.com/mmg10/cfg/main/k8s_tools.sh && chmod +x k8s_tools.sh'
sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O vllm.md https://raw.githubusercontent.com/mmg10/cfg/main/helpers/vllm.md'
sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O dockhand.md https://raw.githubusercontent.com/mmg10/cfg/main/helpers/dockhand.md' 
sudo -H -u ubuntu bash -c 'cd ~ && wget -q -O ai_tools.sh https://raw.githubusercontent.com/mmg10/cfg/main/ai_tools.sh && chmod +x ai_tools.sh'
echo "User data script completed at $(date)"
