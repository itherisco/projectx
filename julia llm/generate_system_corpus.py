#!/usr/bin/env python3
"""
generate_system_corpus.py — Generate synthetic system command / syslog training data
for ITHERIS curriculum scaling Phase 2
"""

import random
import os

COMMANDS = [
    "sudo apt update",
    "sudo apt upgrade",
    "sudo apt install python3",
    "sudo apt remove curl",
    "sudo systemctl start nginx",
    "sudo systemctl stop docker",
    "sudo systemctl status ssh",
    "sudo systemctl enable apache2",
    "sudo systemctl disable firewalld",
    "sudo reboot",
    "sudo shutdown -h now",
    "ls -la /var/log",
    "ls -lh /home",
    "cd /etc && ls",
    "cat /etc/passwd",
    "grep root /etc/shadow",
    "chmod 755 /bin/ls",
    "chown user:group /tmp/test",
    "mkdir -p /backup/2024",
    "rm -rf /tmp/cache",
    "cp -r /home/data /backup/",
    "mv oldfile newfile",
    "tar -czf backup.tar.gz /home",
    "unzip archive.zip",
    "wget https://example.com/file",
    "curl -X GET https://api.example.com",
    "ping -c 4 8.8.8.8",
    "ssh user@hostname",
    "scp file.txt remote:/tmp/",
    "rsync -avz src/ dest/",
    "df -h",
    "du -sh /var/log",
    "free -m",
    "top -b -n 1",
    "ps aux | grep python",
    "kill -9 12345",
    "killall node",
    "bg %1",
    "fg %1",
    "jobs",
    "nohup ./script.sh &",
    "crontab -e",
    "crontab -l",
    "chroot /newroot /bin/bash",
    "iptables -L",
    "ufw allow 22/tcp",
    "ip addr show",
    "route -n",
    "ss -tuln",
    "nslookup example.com",
    "dig example.com",
    "netstat -an",
]

SYSLOG_TEMPLATES = [
    "Mar 15 10:23:45 hostname sshd[1234]: Accepted publickey for user from 192.168.1.100",
    "Mar 15 10:24:12 hostname sudo: user : TTY=pts/0 ; PWD=/home/user ; USER=root ; COMMAND=/bin/apt update",
    "Mar 15 10:25:00 hostname systemd[1]: Started Daily apt download activities.",
    "Mar 15 10:26:30 hostname kernel: [12345.678901] eth0: link up",
    "Mar 15 10:27:15 hostname cron[5678]: (root) CMD (test -x /usr/sbin/anacron)",
    'Mar 15 10:28:00 hostname docker[9012]: Level=info msg="Container started" id=abc123',
    'Mar 15 10:29:45 hostname nginx[3456]: 192.168.1.50 - - [15/Mar/2024:10:29:45 +0000] "GET / HTTP/1.1" 200 612',
    "Mar 15 10:30:22 hostname postfix/smtp[7890]: connect from unknown[10.0.0.5]",
    "Mar 15 10:31:10 hostname audit[1111]: AVC avc: denied { getattr } for path=/etc/shadow",
    "Mar 15 10:32:00 hostname dhcpd[2222]: DHCPDISCOVER from aa:bb:cc:dd:ee:ff via eth0",
]

INTENTS = [
    "update the system packages",
    "check the server status",
    "restart the web service",
    "backup the user directory",
    "find large files on disk",
    "monitor running processes",
    "configure the firewall",
    "connect to remote server",
    "extract the archive",
    "check network connectivity",
]

CONTEXT_PAIRS = [
    ("sudo apt update", "I need to update the package lists"),
    ("sudo systemctl status nginx", "Is my web server running?"),
    ("ls -la /var/log", "Show me what's in the log directory"),
    ("ps aux | grep python", "Find all python processes"),
    ("sudo reboot", "Reboot the system"),
    ("curl https://api.example.com", "Check if the API is responding"),
    ("df -h", "Check disk space usage"),
    ("sudo systemctl start docker", "Start the container daemon"),
    ("chmod 755 script.sh", "Make the script executable"),
    ("mkdir -p /backup/daily", "Create the backup directory"),
    ("tar -czf backup.tar.gz data/", "Compress the data folder"),
    ("sudo ufw allow 22", "Open the SSH port"),
    ("ping -c 3 8.8.8.8", "Test internet connectivity"),
    ("crontab -e", "Edit the scheduled tasks"),
    ("rsync -av /home /backup/", "Sync home to backup"),
]

def generate_command_samples(n=5000):
    samples = []
    for _ in range(n):
        samples.append(random.choice(COMMANDS))
    return samples

def generate_syslog_samples(n=3000):
    samples = []
    for _ in range(n):
        template = random.choice(SYSLOG_TEMPLATES)
        template = template.replace("hostname", random.choice(["server01", "desktop", "router", "devhost"]))
        samples.append(template)
    return samples

def generate_intent_samples(n=2000):
    samples = []
    for _ in range(n):
        cmd = random.choice(COMMANDS)
        intent = random.choice(INTENTS)
        samples.append(f"{cmd} | {intent}")
    return samples

def generate_context_samples(n=2000):
    samples = []
    for _ in range(n):
        cmd, intent = random.choice(CONTEXT_PAIRS)
        samples.append(f"User: {intent}\nCommand: {cmd}")
    return samples

def main():
    output_dir = os.path.dirname(__file__) or "."
    output_file = os.path.join(output_dir, "system_corpus.txt")
    
    print("Generating system command corpus...")
    
    all_samples = []
    all_samples.extend(generate_command_samples(5000))
    all_samples.extend(generate_syslog_samples(3000))
    all_samples.extend(generate_intent_samples(2000))
    all_samples.extend(generate_context_samples(2000))
    
    random.shuffle(all_samples)
    
    with open(output_file, "w") as f:
        for sample in all_samples:
            f.write(sample + "\n")
    
    print(f"Wrote {len(all_samples)} samples to {output_file}")

if __name__ == "__main__":
    main()