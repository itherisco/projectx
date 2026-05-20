# Security Policy

## Project

**ITHERIS/JARVIS - Neuro-Symbolic Autonomous System**

## Supported Versions

| Version | Supported          |
| ------- | ------------------ |
| v1.x    | :white_check_mark: |
| v1.9    | :white_check_mark: (current) |
| v1.0.0 (daemon) | :white_check_mark: |
| pre-release | :warning: Use at own risk |

Pre-release versions are experimental and may contain unresolved security issues. Use them only in isolated test environments.

## Reporting a Vulnerability

We take security vulnerabilities seriously. Please report them through one of the following channels:

- **GitHub Issues**: Open a security advisory in the repository
- **Security Email**: security@itheris.org

When reporting a vulnerability, please include:
- A description of the vulnerability
- Steps to reproduce
- Potential impact assessment
- Any suggested mitigations

You can expect an initial response within 48 hours. We will provide regular updates on the status of your report every 5-7 days until resolution.

## Security Architecture

JARVIS implements defense-in-depth security with the following principles:

- **Fail-closed by default**: All operations require explicit approval
- **Kernel approval**: All actions must be approved by the kernel before execution
- **Seccomp sandboxing**: System call filtering restricts kernel attack surface
- **cgroup resource limits**: CPU, memory, and I/O constraints prevent resource exhaustion
- **AES-256-GCM encryption**: All sensitive data at rest is encrypted

### Security Features

- **Kernel Approval**: Central authority for all action approvals
- **Capability Registry**: Fine-grained permission management
- **Scope Enforcer (RoE)**: Rules of Engagement enforcement
- **Network Watchdog**: Traffic monitoring and control
- **TPM 2.0 Support** (optional): Hardware-based attestation and key storage

## Security Updates

Security updates are released as follows:
- **Critical vulnerabilities**: Within 72 hours of patch availability
- **High-severity issues**: Within 7 days
- **Medium-severity issues**: Within 30 days
- **Low-severity issues**: Included in next monthly release

## Known Security Gaps

- **Authentication Module**: Currently disabled. Awaiting thread-safe SQLite implementation for secure credential storage
- **Network Permissions**: Network watchdog is in beta; some edge cases may not be fully covered
- **TPM 2.0**: Optional feature; systems without TPM rely on software-based security

## Dependency Auditing

This project depends on Rust crates that require regular security auditing. We monitor:
- `cargo audit` results for known vulnerabilities
- RustSec advisories
- Crates.io security notifications

## Julia Kernel Security

The Julia kernel enforces sovereignty through:
- Isolated execution contexts
- Restricted package loading
- Memory bounds checking
- Garbage collection isolation from host system