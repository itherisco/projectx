#!/usr/bin/env bash
#
# purge_env_from_history.sh - Remove .env files from git history using git filter-repo
#
# WARNING: This script performs a destructive operation that rewrites git history.
# Use with extreme caution.

set -euo pipefail

# Safety check: ensure we're in a git repository
if ! git rev-parse --git-dir > /dev/null 2>&1; then
    echo "ERROR: This script must be run from within a git repository."
    exit 1
fi

# Safety check: ensure git filter-repo is installed
if ! command -v git-filter-repo > /dev/null 2>&1; then
    echo "ERROR: git-filter-repo is not installed."
    echo "Install it with: pip install git-filter-repo"
    exit 1
fi

# Display warning
cat << 'EOF'

╔═══════════════════════════════════════════════════════════════════════════════╗
║                                   WARNING                                   ║
║                           DESTRUCTIVE OPERATION                             ║
╚═══════════════════════════════════════════════════════════════════════════════╝

This script will permanently remove ALL .env files from the entire git history.

This operation:
  - Rewrites ALL commits in the repository
  - Changes ALL commit SHAs
  - Requires force pushing to update the remote
  - CANNOT be undone (except by restoring from backups)

Before proceeding, ensure you have:
  1. Backed up your current work
  2. Coordinated with all collaborators
  3. Understood the implications of force pushing

EOF

# Confirm before proceeding
read -p "Do you want to continue? (yes to confirm): " confirm
if [[ "$confirm" != "yes" ]]; then
    echo "Operation cancelled."
    exit 0
fi

# Run git filter-repo to remove .env files
echo "Removing .env files from git history..."
git filter-repo --force --path-glob '.env' --invert-paths

echo ""
echo "Successfully removed .env files from git history."
echo ""
echo "Next steps:"
echo "  1. Verify the changes with: git log --all -- .env"
echo "  2. Add the .env file to .gitignore if not already there"
echo "  3. Force push to update the remote repository:"
echo "     git push origin --force --all"
echo "     git push origin --force --tags"
echo ""
echo " WARNING: Force pushing will overwrite the remote history."
echo " Coordinate with your team before doing this!"