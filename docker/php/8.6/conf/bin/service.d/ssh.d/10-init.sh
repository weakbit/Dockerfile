# Init ssh privilege separation directory
mkdir -p /var/run/sshd
chown root:root /var/run/sshd
chmod 755 /var/run/sshd

# Generate missing host keys at runtime, preserving keys across container restarts.
ssh-keygen -A
