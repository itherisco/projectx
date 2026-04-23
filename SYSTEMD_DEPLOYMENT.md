# Systemd Service Deployment

The `itheris-daemon.service` file has been updated with security hardening fixes. To deploy it as a system service, run the following commands with sudo privileges:

```bash
sudo cp itheris-daemon.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable itheris-daemon.service
sudo systemctl start itheris-daemon.service
```

## Service Status Check

```bash
sudo systemctl status itheris-daemon.service
```

## Service Logs

```bash
sudo journalctl -u itheris-daemon.service -f
```

## Alternative: Manual Startup

If you prefer manual startup or don't have sudo access, use the provided script:

```bash
./run_itheris.sh --no-tui
```

This starts the daemon and Julia brain in the foreground without the TUI interface.
