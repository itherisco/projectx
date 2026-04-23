# ITHERIS Workspace Directory

This directory is the default workspace for ITHERIS file operations.

## Purpose

The workspace provides:
- Sandboxed file storage for ITHERIS operations
- Temporary working space for downloads and processing
- User file storage and retrieval
- Project organization

## Directory Structure

```
workspace/
├── README.md          # This file
├── downloads/         # Downloaded files
├── uploads/          # User uploaded files
├── temp/             # Temporary processing files
├── projects/         # Project directories
│   └── [project-name]/
├── output/           # Generated outputs
└── cache/            # Working cache
```

## Usage

### Via ITHERIS

Ask ITHERIS to:
- "Download this file to my workspace"
- "Create a new project folder for [name]"
- "List files in my workspace"
- "Read the file at workspace/filename.txt"

### Direct File Access

Files in this directory can be accessed directly:
- Through the ITHERIS GUI file browser
- Via the API: `GET /api/workspace/files`
- Direct filesystem access (if permitted by trust level)

## Security

- Files are sandboxed to this directory tree
- Symbolic links outside this directory are not followed
- File operations respect user trust levels
- Suspicious file types are scanned before access
- Quarantine for files from untrusted sources

## Trust Level Permissions

| Trust Level | Permissions |
|-------------|-------------|
| BLOCKED | No access |
| RESTRICTED | Read-only |
| STANDARD | Read, write, delete own files |
| ELEVATED | All file operations, create projects |
| FULL | Administrative access, bypass restrictions |

## Project Structure

Each project in `projects/` can contain:
```
projects/my-project/
├── data/           # Raw data files
├── code/           # Source code/scripts
├── docs/           # Documentation
├── output/         # Generated outputs
└── config.toml     # Project configuration
```

## API Examples

```julia
# List workspace files
files = Workspace.list_files("projects/my-project")

# Read file
content = Workspace.read_file("projects/my-project/data/input.csv")

# Write file
Workspace.write_file("output/result.txt", "Results: ...")

# Create project
Workspace.create_project("new-analysis")

# Download to workspace
Workspace.download("https://example.com/data.csv", "downloads/data.csv")
```

## Cleanup

Temporary files older than 7 days are automatically cleaned.
Project files are preserved until manually deleted.

## Quota

Default storage quota per user: 10GB
Administrators can adjust quotas in user settings.
