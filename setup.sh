#!/bin/bash

# =============================================================================
# Cloned VM Setup Script (Cloud-init Compatible) - Version 4
# =============================================================================
# 
# DESCRIPTION:
#   This script configures a cloned Ubuntu VM with new network settings, 
#   hostname, and essential services. It's designed to quickly set up 
#   cloned VMs in a homelab environment.
#
# FEATURES:
#   1. Network Configuration:
#      - Automatically detects primary network interface (no hardcoded ens18)
#      - Detects and updates netplan configuration (cloud-init or installer)
#      - Sets static IP address with gateway and DNS
#      - Handles multiple network interfaces intelligently
#      - Applies network changes immediately
#
#   2. System Identity:
#      - Updates hostname to provided VM name
#      - Updates /etc/hosts with new IP and hostname
#      - Regenerates unique machine ID
#      - Regenerates SSH host keys for security
#
#   3. Docker Setup:
#      - Installs Docker Engine (if not already installed)
#      - Configures Docker permissions for non-root access
#      - Adds user to docker group
#      - Sets up docker socket permissions
#      - Enables Docker service
#
#   4. Safety Features:
#      - Backs up original network configuration
#      - Checks for existing installations before proceeding
#      - Provides detailed status information
#      - Automatically corrects ownership of /etc/sudoers.d/docker if needed
#      - Dynamic network interface detection for VM flexibility
#
# USAGE: 
#   ./setup-cloned-vm-ver4.sh <vm-name> <ip-address> [interface-name]
#
# EXAMPLES:
#   ./setup-cloned-vm-ver4.sh k8s-master-3 192.168.100.200
#   ./setup-cloned-vm-ver4.sh web-server-1 192.168.100.201 enp6s18
#   ./setup-cloned-vm-ver4.sh docker-host-2 192.168.100.202
#
# REQUIREMENTS:
#   - Ubuntu with netplan (18.04+)
#   - sudo privileges
#   - Internet connection for Docker installation
#
# NETWORK ASSUMPTIONS:
#   - Subnet: 192.168.100.0/24
#   - Gateway: 192.168.100.1
#   - DNS: 192.168.100.1, 1.1.1.1
#   - Search domain: metrolab.local
#   - Network interface: Auto-detected (or manually specified)
#
# POST-SETUP:
#   - Reboot recommended to ensure all changes take effect
#   - User must log out/in for Docker group membership to activate
#   - GitHub MCP Server ready to use with configured Docker setup
# =============================================================================

VM_NAME=$1
IP_ADDRESS=$2
INTERFACE_NAME=$3  # Optional: manually specify interface name

if [ -z "$VM_NAME" ] || [ -z "$IP_ADDRESS" ]; then
    echo "Usage: $0 <vm-name> <ip-address> [interface-name]"
    echo "Example: $0 k8s-master-3 192.168.100.200"
    echo "Example: $0 web-server-1 192.168.100.201 enp6s18"
    exit 1
fi

echo "Setting up cloned VM: $VM_NAME with IP: $IP_ADDRESS"

# Function to detect primary network interface
detect_network_interface() {
    echo "Detecting network interface..."
    
    # Get all network interfaces excluding loopback and virtual interfaces
    INTERFACES=$(ip link show | grep -E '^[0-9]+:' | grep -v 'lo:' | grep -v 'docker' | grep -v 'br-' | grep -v 'veth' | awk -F': ' '{print $2}' | awk '{print $1}')
    
    # Convert to array
    INTERFACE_ARRAY=($INTERFACES)
    
    echo "Available network interfaces:"
    for i in "${!INTERFACE_ARRAY[@]}"; do
        IFACE="${INTERFACE_ARRAY[$i]}"
        STATUS=$(ip link show $IFACE | grep -o 'state [A-Z]*' | awk '{print $2}')
        echo "  [$((i+1))] $IFACE (State: $STATUS)"
    done
    
    # If interface name was provided manually, use it
    if [ -n "$INTERFACE_NAME" ]; then
        if [[ " ${INTERFACE_ARRAY[@]} " =~ " ${INTERFACE_NAME} " ]]; then
            echo "Using manually specified interface: $INTERFACE_NAME"
            SELECTED_INTERFACE="$INTERFACE_NAME"
            return 0
        else
            echo "Error: Specified interface '$INTERFACE_NAME' not found"
            echo "Available interfaces: ${INTERFACE_ARRAY[@]}"
            exit 1
        fi
    fi
    
    # Auto-select the first active interface
    for IFACE in "${INTERFACE_ARRAY[@]}"; do
        STATE=$(cat /sys/class/net/$IFACE/operstate 2>/dev/null || echo "unknown")
        if [[ "$STATE" == "up" ]] || [[ "$STATE" == "unknown" ]]; then
            SELECTED_INTERFACE="$IFACE"
            echo "Auto-selected active interface: $SELECTED_INTERFACE (State: $STATE)"
            return 0
        fi
    done
    
    # If no active interface found, use the first available
    if [ ${#INTERFACE_ARRAY[@]} -gt 0 ]; then
        SELECTED_INTERFACE="${INTERFACE_ARRAY[0]}"
        echo "No active interface found, using first available: $SELECTED_INTERFACE"
        return 0
    else
        echo "Error: No suitable network interface found"
        exit 1
    fi
}

# Detect the network interface to use
detect_network_interface

echo "Selected network interface: $SELECTED_INTERFACE"

# Detect netplan configuration file
NETPLAN_FILE=""
if [ -f "/etc/netplan/50-cloud-init.yaml" ]; then
    NETPLAN_FILE="/etc/netplan/50-cloud-init.yaml"
    echo "Found cloud-init netplan configuration"
elif [ -f "/etc/netplan/00-installer-config.yaml" ]; then
    NETPLAN_FILE="/etc/netplan/00-installer-config.yaml"
    echo "Found installer netplan configuration"
else
    echo "Error: No netplan configuration file found"
    exit 1
fi

echo "Using netplan file: $NETPLAN_FILE"

# Step 1: Backup current network config
echo "1. Backing up network configuration..."
sudo cp "$NETPLAN_FILE" "${NETPLAN_FILE}.backup"

# Step 2: Update network configuration
echo "2. Updating network configuration for interface: $SELECTED_INTERFACE..."
cat > /tmp/netplan-config.yaml << EOF
# $VM_NAME Network Configuration
network:
  ethernets:
    $SELECTED_INTERFACE:
      dhcp4: false
      addresses:
        - $IP_ADDRESS/24
      routes:
        - to: default
          via: 192.168.100.1
      nameservers:
        addresses:
          - 192.168.100.1
          - 1.1.1.1
        search:
          - metrolab.local
  version: 2
EOF

sudo mv /tmp/netplan-config.yaml "$NETPLAN_FILE"
sudo chmod 600 "$NETPLAN_FILE"

# Step 3: Apply network configuration
echo "3. Applying network configuration..."
sudo netplan apply

# Step 4: Update hostname
echo "4. Setting hostname to $VM_NAME..."
sudo hostnamectl set-hostname $VM_NAME

# Step 5: Update /etc/hosts
echo "5. Updating /etc/hosts..."
echo "$IP_ADDRESS $VM_NAME" | sudo tee -a /etc/hosts

# Step 6: Regenerate machine ID
echo "6. Regenerating machine ID..."
sudo rm -f /etc/machine-id
sudo systemd-machine-id-setup

# Step 7: Regenerate SSH host keys
echo "7. Regenerating SSH host keys..."
sudo rm -f /etc/ssh/ssh_host_*
sudo ssh-keygen -A
sudo systemctl restart ssh

# Step 8: Install sshpass
echo "8. Installing sshpass..."
if command -v sshpass &> /dev/null; then
    echo "sshpass is already installed, skipping installation"
else
    echo "Installing sshpass..."
    sudo apt-get update
    sudo apt-get install -y sshpass
    echo "sshpass installation completed"
fi

# Step 9: Install Docker
echo "9. Installing Docker..."
if command -v docker &> /dev/null; then
    echo "Docker is already installed, skipping installation"
else
    echo "Installing Docker..."
    
    # Update package index
    sudo apt-get update
    
    # Install packages to allow apt to use a repository over HTTPS
    sudo apt-get install -y \
        ca-certificates \
        curl \
        gnupg \
        lsb-release
    
    # Add Docker's official GPG key
    sudo mkdir -p /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    
    # Set up the repository
    echo \
      "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
      $(lsb_release -cs) stable" | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
    
    # Update package index again
    sudo apt-get update
    
    # Install Docker Engine
    sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    
    # Start and enable Docker service
    sudo systemctl start docker
    sudo systemctl enable docker
    
    echo "Docker installation completed"
fi

# Step 10: Configure Docker permissions
echo "10. Configuring Docker permissions..."
if command -v docker &> /dev/null; then
    echo "Docker found, configuring permissions..."
    
    # Get the actual user (not root when using sudo)
    if [ -n "$SUDO_USER" ]; then
        ACTUAL_USER="$SUDO_USER"
    else
        ACTUAL_USER=$(whoami)
    fi
    
    echo "Configuring Docker permissions for user: $ACTUAL_USER"
    
    # Create docker group if it doesn't exist
    if ! getent group docker > /dev/null 2>&1; then
        sudo groupadd docker
        echo "Created docker group"
    fi
    
    # Add current user to docker group
    sudo usermod -aG docker $ACTUAL_USER
    echo "Added user $ACTUAL_USER to docker group"
    
    # Set docker socket permissions
    if [ -S /var/run/docker.sock ]; then
        sudo chgrp docker /var/run/docker.sock
        echo "Updated docker socket permissions"
    fi
    
    # Configure Docker Compose permissions
    echo "Configuring Docker Compose permissions..."
    
    # Test Docker Compose availability
    if command -v docker-compose &> /dev/null; then
        echo "docker-compose (standalone) found"
        # Create symlink for user accessibility if needed
        if [ ! -f "/usr/local/bin/docker-compose" ]; then
            DOCKER_COMPOSE_PATH=$(which docker-compose)
            sudo ln -sf "$DOCKER_COMPOSE_PATH" /usr/local/bin/docker-compose
            echo "Created docker-compose symlink"
        fi
    fi
    
    # Check for Docker Compose plugin (modern approach)
    if docker compose version &> /dev/null; then
        echo "docker compose plugin found"
    fi
    
    # Set up sudoers entry for docker-compose (if needed for specific commands)
    echo "Setting up sudoers configuration for Docker commands..."
    cat > /tmp/docker-sudoers << EOF
# Allow docker group members to run docker and docker-compose without sudo
%docker ALL=(ALL) NOPASSWD: /usr/bin/docker, /usr/local/bin/docker-compose, /usr/bin/docker-compose
EOF

    # Check and fix ownership of /etc/sudoers.d/docker before moving the new file
    SUDOERS_DOCKER_FILE="/etc/sudoers.d/docker"
    if [ -f "$SUDOERS_DOCKER_FILE" ]; then
        OWNER_ID=$(stat -c "%u" "$SUDOERS_DOCKER_FILE")
        if [ "$OWNER_ID" -ne 0 ]; then
            echo "Correcting ownership of $SUDOERS_DOCKER_FILE from UID $OWNER_ID to root (0)..."
            sudo chown root:root "$SUDOERS_DOCKER_FILE"
        fi
    fi

    sudo mv /tmp/docker-sudoers "$SUDOERS_DOCKER_FILE"
    sudo chmod 440 "$SUDOERS_DOCKER_FILE"
    echo "Updated sudoers configuration for Docker commands"
    
    # Create docker directory for user config
    sudo -u $ACTUAL_USER mkdir -p /home/$ACTUAL_USER/.docker
    sudo chown $ACTUAL_USER:$ACTUAL_USER /home/$ACTUAL_USER/.docker
    
    echo "Docker configuration completed. User $ACTUAL_USER will need to log out and back in for group changes to take effect."
    echo "Available Docker Compose commands:"
    echo "  - docker compose (recommended, plugin-based)"
    echo "  - docker-compose (standalone, if installed)"
else
    echo "Docker not found, skipping Docker configuration"
fi

# Step 11: Show results
echo "11. Setup completed!"
echo "VM Name: $VM_NAME"
echo "IP Address: $IP_ADDRESS"
echo "Network Interface: $SELECTED_INTERFACE"
echo "Netplan file: $NETPLAN_FILE"
echo "Machine ID: $(cat /etc/machine-id)"
echo ""
echo "Network status:"
ip addr show $SELECTED_INTERFACE | grep "inet " || echo "Interface $SELECTED_INTERFACE not found or no IP assigned yet"
echo ""
echo "SSH service status:"
sudo systemctl status ssh --no-pager -l

# Step 12: GitHub SSH key integration
echo "12. Adding GitHub public key for user 'meofficeserver'..."

GITHUB_USER="meofficeserver"
TARGET_USER="$ACTUAL_USER"
SSH_DIR="/home/$TARGET_USER/.ssh"
AUTHORIZED_KEYS="$SSH_DIR/authorized_keys"

sudo mkdir -p "$SSH_DIR"
sudo chmod 700 "$SSH_DIR"
sudo chown $TARGET_USER:$TARGET_USER "$SSH_DIR"

curl -s https://github.com/$GITHUB_USER.keys | sudo tee -a "$AUTHORIZED_KEYS" > /dev/null
sudo chmod 600 "$AUTHORIZED_KEYS"
sudo chown $TARGET_USER:$TARGET_USER "$AUTHORIZED_KEYS"

echo "GitHub SSH keys for '$GITHUB_USER' added to $AUTHORIZED_KEYS"

echo ""
echo "13. Configuring passwordless sudo for the primary user..."

# Determine the actual user if not already set
if [ -z "$ACTUAL_USER" ]; then
    if [ -n "$SUDO_USER" ]; then
        ACTUAL_USER="$SUDO_USER"
    else
        ACTUAL_USER="$(whoami)"
    fi
fi

if [ "$ACTUAL_USER" = "root" ]; then
    echo "Running as root; passwordless sudo is not applicable."
else
    SUDOERS_TMP="/tmp/${ACTUAL_USER}-nopasswd-sudoers"
    SUDOERS_DEST="/etc/sudoers.d/010_${ACTUAL_USER}-nopasswd"

    cat > "$SUDOERS_TMP" << EOF
$ACTUAL_USER ALL=(ALL) NOPASSWD:ALL
EOF

    # Validate syntax before installing
    if sudo visudo -cf "$SUDOERS_TMP" >/dev/null 2>&1; then
        sudo mv "$SUDOERS_TMP" "$SUDOERS_DEST"
        sudo chown root:root "$SUDOERS_DEST"
        sudo chmod 440 "$SUDOERS_DEST"
        echo "Passwordless sudo enabled for user: $ACTUAL_USER"
    else
        echo "visudo validation failed; not applying passwordless sudo."
        rm -f "$SUDOERS_TMP"
    fi
fi

echo ""
echo "Setup completed! Please reboot the system to ensure all changes take effect."
echo "sudo reboot" 
