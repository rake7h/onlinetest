#!/bin/bash

# Sitespeed.io Onlinetest Cleanup Script
# This script removes test history from both database and MinIO storage

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo -e "${YELLOW}========================================${NC}"
echo -e "${YELLOW}  Sitespeed.io Onlinetest Cleanup Tool  ${NC}"
echo -e "${YELLOW}========================================${NC}"
echo ""

# Load environment variables from .env file
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/.env" ]; then
    # Only export valid variable names (no dots allowed)
    export $(grep -v '^#' "$SCRIPT_DIR/.env" | grep -v '\.' | xargs)
fi

# Default values if not set in .env
POSTGRESQL_USER=${POSTGRESQL_USER:-sitespeedio}
POSTGRESQL_DB=${POSTGRESQL_DB:-sitespeedio}
MINIO_USER=${MINIO_USER:-sitespeedio}
MINIO_PASSWORD=${MINIO_PASSWORD:-CHANGE_ME_MINIO_PASSWORD}
MINIO_MC_DOCKER_VERSION=${MINIO_MC_DOCKER_VERSION:-RELEASE.2025-08-13T08-35-41Z}

# Function to show current stats
show_stats() {
    echo -e "${YELLOW}Current Statistics:${NC}"
    
    # Count database records
    DB_COUNT=$(docker exec onlinetest-postgresql-1 psql -U $POSTGRESQL_USER -d $POSTGRESQL_DB -t -c "SELECT COUNT(*) FROM sitespeed_io_test_runs;" 2>/dev/null | tr -d ' ' || echo "0")
    echo "  Database records: $DB_COUNT"
    
    # Count MinIO objects using alpine with mc
    MINIO_COUNT=$(docker run --rm --network=skynet --entrypoint="" minio/mc:$MINIO_MC_DOCKER_VERSION /bin/sh -c "mc alias set minio http://minio:9000 $MINIO_USER $MINIO_PASSWORD >/dev/null 2>&1 && mc ls --recursive minio/sitespeedio/ 2>/dev/null | wc -l" 2>/dev/null | tr -d ' ' || echo "0")
    echo "  MinIO objects: $MINIO_COUNT"
    echo ""
}

# Function to cleanup database
cleanup_database() {
    echo -e "${YELLOW}Cleaning up database...${NC}"
    
    DELETED=$(docker exec onlinetest-postgresql-1 psql -U $POSTGRESQL_USER -d $POSTGRESQL_DB -t -c "DELETE FROM sitespeed_io_test_runs RETURNING *;" 2>/dev/null | grep -c "^" || echo "0")
    
    echo -e "${GREEN}✓ Deleted $DELETED records from database${NC}"
}

# Function to cleanup MinIO
cleanup_minio() {
    echo -e "${YELLOW}Cleaning up MinIO storage...${NC}"
    
    docker run --rm --network=skynet --entrypoint="" minio/mc:$MINIO_MC_DOCKER_VERSION /bin/sh -c "
        mc alias set minio http://minio:9000 $MINIO_USER $MINIO_PASSWORD >/dev/null 2>&1
        mc rm --recursive --force minio/sitespeedio/ 2>/dev/null || true
    "
    
    echo -e "${GREEN}✓ Deleted all files from MinIO storage${NC}"
}

# Function to cleanup only failed tests
cleanup_failed_only() {
    echo -e "${YELLOW}Cleaning up failed tests only...${NC}"
    
    # Get failed test URLs from database before deleting
    FAILED_PATHS=$(docker exec onlinetest-postgresql-1 psql -U $POSTGRESQL_USER -d $POSTGRESQL_DB -t -c "SELECT result_url FROM sitespeed_io_test_runs WHERE status = 'failed';" 2>/dev/null || echo "")
    
    # Delete failed records from database
    DELETED=$(docker exec onlinetest-postgresql-1 psql -U $POSTGRESQL_USER -d $POSTGRESQL_DB -t -c "DELETE FROM sitespeed_io_test_runs WHERE status = 'failed' RETURNING *;" 2>/dev/null | grep -c "^" || echo "0")
    
    echo -e "${GREEN}✓ Deleted $DELETED failed test records from database${NC}"
}

# Function to cleanup old tests
cleanup_old_tests() {
    local DAYS=$1
    echo -e "${YELLOW}Cleaning up tests older than $DAYS days...${NC}"
    
    DELETED=$(docker exec onlinetest-postgresql-1 psql -U $POSTGRESQL_USER -d $POSTGRESQL_DB -t -c "DELETE FROM sitespeed_io_test_runs WHERE added_date < NOW() - INTERVAL '$DAYS days' RETURNING *;" 2>/dev/null | grep -c "^" || echo "0")
    
    echo -e "${GREEN}✓ Deleted $DELETED old test records from database${NC}"
    echo -e "${YELLOW}Note: MinIO files for old tests need manual cleanup${NC}"
}

# Main menu
show_menu() {
    echo "Choose cleanup option:"
    echo "  1) Delete ALL test history (database + MinIO)"
    echo "  2) Delete database records only"
    echo "  3) Delete MinIO files only"
    echo "  4) Delete failed tests only (database)"
    echo "  5) Delete tests older than N days (database)"
    echo "  6) Show current statistics"
    echo "  7) Exit"
    echo ""
    read -p "Enter choice [1-7]: " choice
    
    case $choice in
        1)
            read -p "Are you sure you want to delete ALL test history? (yes/no): " confirm
            if [ "$confirm" = "yes" ]; then
                cleanup_database
                cleanup_minio
                echo -e "${GREEN}✓ Complete cleanup finished!${NC}"
            else
                echo "Cancelled."
            fi
            ;;
        2)
            read -p "Are you sure you want to delete all database records? (yes/no): " confirm
            if [ "$confirm" = "yes" ]; then
                cleanup_database
            else
                echo "Cancelled."
            fi
            ;;
        3)
            read -p "Are you sure you want to delete all MinIO files? (yes/no): " confirm
            if [ "$confirm" = "yes" ]; then
                cleanup_minio
            else
                echo "Cancelled."
            fi
            ;;
        4)
            cleanup_failed_only
            ;;
        5)
            read -p "Delete tests older than how many days? " days
            if [[ "$days" =~ ^[0-9]+$ ]]; then
                cleanup_old_tests $days
            else
                echo "Invalid number."
            fi
            ;;
        6)
            show_stats
            ;;
        7)
            echo "Goodbye!"
            exit 0
            ;;
        *)
            echo "Invalid choice."
            ;;
    esac
}

# Check if containers are running
if ! docker ps | grep -q "onlinetest-postgresql-1"; then
    echo -e "${RED}Error: PostgreSQL container is not running${NC}"
    exit 1
fi

# Parse command line arguments for non-interactive mode
case "$1" in
    --all)
        cleanup_database
        cleanup_minio
        echo -e "${GREEN}✓ Complete cleanup finished!${NC}"
        ;;
    --db)
        cleanup_database
        ;;
    --minio)
        cleanup_minio
        ;;
    --failed)
        cleanup_failed_only
        ;;
    --older-than)
        if [ -n "$2" ]; then
            cleanup_old_tests $2
        else
            echo "Usage: $0 --older-than <days>"
            exit 1
        fi
        ;;
    --stats)
        show_stats
        ;;
    --help|-h)
        echo "Usage: $0 [OPTION]"
        echo ""
        echo "Options:"
        echo "  --all           Delete all test history (database + MinIO)"
        echo "  --db            Delete database records only"
        echo "  --minio         Delete MinIO files only"
        echo "  --failed        Delete failed tests only"
        echo "  --older-than N  Delete tests older than N days"
        echo "  --stats         Show current statistics"
        echo "  --help          Show this help message"
        echo ""
        echo "Without options, runs in interactive mode."
        ;;
    *)
        # Interactive mode
        show_stats
        show_menu
        ;;
esac
