#cloud-config
users:
  - name: migrate
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - ${SSH_PUB_KEY}
packages:
  - open-vm-tools
  - cryptsetup
runcmd:
  - [ bash, -c, "mkfs.ext4 -q -L optplain /dev/sdb && mkdir -p /data && echo 'LABEL=optplain /data ext4 defaults,nofail 0 2' >> /etc/fstab && mount /data && echo plain-disk-marker > /data/marker.txt && sync" ]
  - [ bash, -c, "printf %s '${LUKS_PASSPHRASE}' | cryptsetup luksFormat --type luks2 -q /dev/sdc - && printf %s '${LUKS_PASSPHRASE}' | cryptsetup open /dev/sdc optsecret - && mkfs.ext4 -q /dev/mapper/optsecret && mount /dev/mapper/optsecret /mnt && echo luks-disk-marker > /mnt/marker.txt && sync && umount /mnt && cryptsetup close optsecret" ]
  - [ systemctl, enable, --now, vmtoolsd ]
