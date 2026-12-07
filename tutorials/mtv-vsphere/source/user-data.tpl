#cloud-config
users:
  - name: migrate
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - ${SSH_PUB_KEY}
packages:
  - open-vm-tools
runcmd:
  - [ bash, -c, "openssl enc -aes-256-ctr -md sha256 -pass pass:${PAYLOAD_TOKEN} -nosalt < <(head -c 67108864 /dev/zero) > /var/tmp/payload.bin" ]
  - [ bash, -c, "sha256sum /var/tmp/payload.bin > /var/tmp/payload.sha256" ]
  - [ systemctl, enable, --now, vmtoolsd ]
