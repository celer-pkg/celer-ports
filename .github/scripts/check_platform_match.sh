#!/bin/bash
# Check whether a port.toml has a build_config matching the given platform.
#
# Usage:   check_platform_match.sh <port.toml> <platform>
# Example: check_platform_match.sh g/glslang/1.4.335.0/port.toml x86_64-linux-ubuntu-22.04-gcc-11.5.0
#
# The platform name refers to conf/platforms/<platform>.toml, which exists
# after `celer init` in the workspace.
#
# Exit codes:
#   0  at least one build_config matches: the port should be built
#   1  no build_config matches (or an input file is missing): skip this platform
#   2  configuration error in port.toml or in the platform toml

set -e

PORT_TOML="$1"
PLATFORM="$2"

echo "-- Input argument: PORT_TOML=${PORT_TOML}"
echo "-- Input argument: PLATFORM=${PLATFORM}"

if [ ! -f "$PORT_TOML" ]; then
  echo "ERROR: Port TOML not found: $PORT_TOML" >&2
  exit 1
fi

PLATFORM_TOML="conf/platforms/${PLATFORM}.toml"
if [ ! -f "$PLATFORM_TOML" ] && [ -f "../$PLATFORM_TOML" ]; then
  PLATFORM_TOML="../$PLATFORM_TOML"
fi
if [ ! -f "$PLATFORM_TOML" ]; then
  echo "ERROR: Platform TOML not found in workspace: conf/platforms/${PLATFORM}.toml" >&2
  exit 1
fi

# Install yq if not available (TOML parser)
if ! command -v yq &> /dev/null; then
  echo "Installing yq for TOML parsing locally..."

  # Detect OS and download appropriate yq binary
  case "$(uname -s)" in
    Linux*)
      YQ_BINARY="yq_linux_amd64"
      YQ_NAME="yq"
      ;;
    Darwin*)
      YQ_BINARY="yq_darwin_amd64"
      YQ_NAME="yq"
      ;;
    MINGW*|MSYS*|CYGWIN*)
      YQ_BINARY="yq_windows_amd64.exe"
      YQ_NAME="yq.exe"
      ;;
    *)
      echo "ERROR: Unsupported OS: $(uname -s)" >&2
      exit 1
      ;;
  esac

  curl -sSL -o "./$YQ_NAME" "https://github.com/mikefarah/yq/releases/latest/download/$YQ_BINARY"
  chmod +x "./$YQ_NAME"
  export PATH="$(pwd):$PATH"
else
  # If yq is not in PATH but exists in current dir, add it to PATH
  if [ -f "./yq" ] || [ -f "./yq.exe" ]; then
      export PATH="$(pwd):$PATH"
  fi
fi

# Read one field from a toml file with yq, lowercased.
# A missing field (yq prints "null") becomes an empty string.
read_toml_as_lower() {
  local field="$1"
  local toml_file="$2"
  local value

  value=$(yq eval "${field}" "$toml_file" 2>/dev/null | tr '[:upper:]' '[:lower:]')

  # Step 2: treat empty/null as empty string.
  if [ -z "$value" ] || [ "$value" = "null" ]; then
    echo ""
  else
    echo "$value"
  fi
}

# True when a string is a single lowercase word: letters, digits or
# underscores, nothing else.
is_lowercase() {
  echo "$1" | grep -qE '^[a-z0-9_]+$'
}

# The first two segments of a version string: "14.50.35717" -> "14.50".
# A missing second segment counts as 0 ("9" -> "9.0") — the same rule celer
# applies to toolchain_version.
minor_version() {
  local version="$1"
  local major minor patch

  # Split on dots; the third variable absorbs the patch segment.
  IFS='.' read -r major minor patch <<< "$version"
  if [ -z "$minor" ]; then
    minor=0
  fi
  echo "${major}.${minor}"
}

# Numeric >= comparison of two "major.minor" strings (the output of minor_version).
# Segments are compared as numbers, so 9.10 > 9.5, unlike a plain string comparison.
version_gte() {
  local left="$1" right="$2"
  local left_major left_minor right_major right_minor

  IFS='.' read -r left_major left_minor <<< "$left"
  IFS='.' read -r right_major right_minor <<< "$right"

  if [ "$left_major" -gt "$right_major" ]; then return 0; fi
  if [ "$left_major" -lt "$right_major" ]; then return 1; fi
  [ "$left_minor" -ge "$right_minor" ]
}

# Rank of a C++ standard, ordered from oldest to newest. The order must match
# buildsystems.CXXStandards in celer. An unknown value returns -1.
cxx_standard_rank() {
  case "$1" in
    c++98) echo 0 ;;
    c++11) echo 1 ;;
    c++14) echo 2 ;;
    c++17) echo 3 ;;
    c++20) echo 4 ;;
    c++23) echo 5 ;;
    *) echo -1 ;;
  esac
}

# Rank of a C standard, ordered from oldest to newest. The order must match
# buildsystems.CStandards in celer. An unknown value returns -1.
c_standard_rank() {
  case "$1" in
    c90) echo 0 ;;
    c99) echo 1 ;;
    c11) echo 2 ;;
    c17) echo 3 ;;
    c23) echo 4 ;;
    *) echo -1 ;;
  esac
}

# ============================== Read platform ============================== #

PLATFORM_SYSTEM_NAME=$(read_toml_as_lower '.toolchain.system_name' "$PLATFORM_TOML")
PLATFORM_PROCESSOR=$(read_toml_as_lower '.toolchain.system_processor' "$PLATFORM_TOML")
PLATFORM_TOOLCHAIN_NAME=$(read_toml_as_lower '.toolchain.name' "$PLATFORM_TOML")
PLATFORM_TOOLCHAIN_VERSION=$(read_toml_as_lower '.toolchain.version' "$PLATFORM_TOML")
PLATFORM_C_STANDARD=$(read_toml_as_lower '.toolchain.c_standard' "$PLATFORM_TOML")
PLATFORM_CXX_STANDARD=$(read_toml_as_lower '.toolchain.cxx_standard' "$PLATFORM_TOML")

echo "-- Read PLATFORM_SYSTEM_NAME: ${PLATFORM_SYSTEM_NAME}"
echo "-- Read PLATFORM_PROCESSOR: ${PLATFORM_PROCESSOR}"
echo "-- Read PLATFORM_TOOLCHAIN_NAME: ${PLATFORM_TOOLCHAIN_NAME}"
echo "-- Read PLATFORM_TOOLCHAIN_VERSION: ${PLATFORM_TOOLCHAIN_VERSION}"
echo "-- Read PLATFORM_C_STANDARD: ${PLATFORM_C_STANDARD}"
echo "-- Read PLATFORM_CXX_STANDARD: ${PLATFORM_CXX_STANDARD}"

if [ -z "$PLATFORM_SYSTEM_NAME" ]; then
  echo "ERROR: Platform $PLATFORM_TOML has no toolchain.system_name" >&2
  exit 2
fi

if [ -n "$PLATFORM_C_STANDARD" ] && [ "$(c_standard_rank "$PLATFORM_C_STANDARD")" -lt 0 ]; then
  echo "ERROR: Invalid toolchain.c_standard '$PLATFORM_C_STANDARD' in $PLATFORM_TOML" >&2
  exit 2
fi

if [ -n "$PLATFORM_CXX_STANDARD" ] && [ "$(cxx_standard_rank "$PLATFORM_CXX_STANDARD")" -lt 0 ]; then
  echo "ERROR: Invalid toolchain.cxx_standard '$PLATFORM_CXX_STANDARD' in $PLATFORM_TOML" >&2
  exit 2
fi

# ============================ Match build_configs ========================== #

# Check if any build_config matches.
# If both system_name and system_processor are omitted, it matches all platforms.
MATCH_FOUND=false

BUILD_CONFIGS_COUNT=$(yq eval '.build_configs | length' "$PORT_TOML" 2>/dev/null)

if [ "$BUILD_CONFIGS_COUNT" = "0" ] || [ "$BUILD_CONFIGS_COUNT" = "null" ]; then
  echo "ERROR: No build_configs found in $PORT_TOML" >&2
  exit 2
fi

for ((i=0; i<BUILD_CONFIGS_COUNT; i++)); do
  # Read the system_names array as JSON, then convert it to a
  # space-separated lowercase string. This is more reliable than trying to
  # parse yq's YAML list output.
  SYSTEM_NAMES_JSON=$(yq eval ".build_configs[$i].system_names | @json" "$PORT_TOML" 2>/dev/null || echo '""')
  echo "-- Raw JSON SYSTEM_NAMES: ${SYSTEM_NAMES_JSON}"

  if [ "$SYSTEM_NAMES_JSON" = '""' ] || [ "$SYSTEM_NAMES_JSON" = "null" ] || [ -z "$SYSTEM_NAMES_JSON" ]; then
    SYSTEM_NAMES=""
  else
    if command -v jq &> /dev/null; then
      # Turn ["linux","windows"] into "linux windows" (lowercased).
      SYSTEM_NAMES=$(echo "$SYSTEM_NAMES_JSON" | jq -r 'if type == "array" then map(ascii_downcase) | join(" ") elif type == "null" then "" else . | ascii_downcase end' 2>/dev/null || echo "")
    else
      # Fallback for runners without jq: turn the JSON array into plain words
      # by mapping every bracket, quote and comma to a space.
      SYSTEM_NAMES=$(echo "$SYSTEM_NAMES_JSON" | tr '[],"' ' ' | tr '[:upper:]' '[:lower:]')
    fi
  fi

  echo "-- Parsed SYSTEM_NAMES in build_config($i): |${SYSTEM_NAMES}|"

  # If system_names is not specified, fall back to system_name.
  SYSTEM_NAME=""
  if [ -z "$SYSTEM_NAMES" ]; then
    SYSTEM_NAME=$(read_toml_as_lower ".build_configs[$i].system_name" "$PORT_TOML")
    echo "-- No SYSTEM_NAMES, fallback to SYSTEM_NAME in build_config($i): |${SYSTEM_NAME}|"
  fi

  SYSTEM_PROCESSOR=$(read_toml_as_lower ".build_configs[$i].system_processor" "$PORT_TOML")
  echo "-- SYSTEM_PROCESSOR in build_config($i): |${SYSTEM_PROCESSOR}|"

  TOOLCHAIN_NAME=$(read_toml_as_lower ".build_configs[$i].toolchain_name" "$PORT_TOML")
  echo "-- TOOLCHAIN_NAME in build_config($i): |${TOOLCHAIN_NAME}|"

  TOOLCHAIN_VERSION=$(read_toml_as_lower ".build_configs[$i].toolchain_version" "$PORT_TOML")
  echo "-- TOOLCHAIN_VERSION in build_config($i): |${TOOLCHAIN_VERSION}|"

  CXX_STANDARD=$(read_toml_as_lower ".build_configs[$i].cxx_standard" "$PORT_TOML")
  echo "-- CXX_STANDARD in build_config($i): |${CXX_STANDARD}|"

  # cxx_standard declares the minimum C++ standard the port requires. Its value
  # must be one of the known standards when specified.
  if [ -n "$CXX_STANDARD" ] && [ "$(cxx_standard_rank "$CXX_STANDARD")" -lt 0 ]; then
    echo "ERROR: Invalid cxx_standard '$CXX_STANDARD' in $PORT_TOML (build_configs[$i])" >&2
    exit 2
  fi

  C_STANDARD=$(read_toml_as_lower ".build_configs[$i].c_standard" "$PORT_TOML")
  echo "-- C_STANDARD in build_config($i): |${C_STANDARD}|"

  # c_standard declares the minimum C standard the port requires. Its value must
  # be one of the known standards when specified.
  if [ -n "$C_STANDARD" ] && [ "$(c_standard_rank "$C_STANDARD")" -lt 0 ]; then
    echo "ERROR: Invalid c_standard '$C_STANDARD' in $PORT_TOML (build_configs[$i])" >&2
    exit 2
  fi

  # toolchain_version declares the minimum required toolchain version
  # (compared on major.minor), so it must be dotted numbers.
  if [ -n "$TOOLCHAIN_VERSION" ] && ! echo "$TOOLCHAIN_VERSION" | grep -qE '^[0-9]+(\.[0-9]+)*$'; then
    echo "ERROR: Invalid toolchain_version '$TOOLCHAIN_VERSION' in $PORT_TOML (build_configs[$i]): expected dotted numbers like 9.5.0 (minimum required version)" >&2
    exit 2
  fi

  # Check system_name_except / system_names_except (platform exclusion list)
  SYSTEM_NAME_EXCEPT=$(read_toml_as_lower ".build_configs[$i].system_name_except" "$PORT_TOML")
  echo "-- SYSTEM_NAME_EXCEPT in build_config($i): |${SYSTEM_NAME_EXCEPT}|"
  if [ -n "$SYSTEM_NAME_EXCEPT" ] && [ "$SYSTEM_NAME_EXCEPT" = "$PLATFORM_SYSTEM_NAME" ]; then
    echo "-- Platform $PLATFORM_SYSTEM_NAME excluded by system_name_except"
    continue
  fi
  # Check system_names_except (array form) — each element excludes that platform.
  # grep -qix: quiet, case-insensitive, whole-line match.
  if yq eval ".build_configs[$i].system_names_except[]" "$PORT_TOML" 2>/dev/null | grep -qix "$PLATFORM_SYSTEM_NAME"; then
    echo "-- Platform $PLATFORM_SYSTEM_NAME excluded by system_names_except"
    continue
  fi

  # system_names/system_name are extensible, so only validate token format
  # when specified.
  if [ -n "$SYSTEM_NAMES" ]; then
    for token in $SYSTEM_NAMES; do
      if ! is_lowercase "$token"; then
        echo "ERROR: Invalid system_name '$token' in $PORT_TOML (build_configs[$i].system_names)" >&2
        exit 2
      fi
    done
  fi
  if [ -n "$SYSTEM_NAME" ] && ! is_lowercase "$SYSTEM_NAME"; then
    echo "ERROR: Invalid system_name '$SYSTEM_NAME' in $PORT_TOML (build_configs[$i])" >&2
    exit 2
  fi

  # system_processor is extensible (current common values: aarch64, x86_64),
  # so only validate it is a non-empty normalized token when specified.
  if [ -n "$SYSTEM_PROCESSOR" ] && ! is_lowercase "$SYSTEM_PROCESSOR"; then
    echo "ERROR: Invalid system_processor '$SYSTEM_PROCESSOR' in $PORT_TOML (build_configs[$i])" >&2
    exit 2
  fi

  # A config with no selector at all matches every platform. The grep on the
  # raw config block is a safety net: a selector that is present but empty
  # still means "not a match-all". The patterns cover the *_except and
  # toolchain_* variants too ("system_name" also matches "system_names",
  # "system_names_except" and so on).
  SELECTOR_LINE_COUNT=$(yq eval ".build_configs[$i]" "$PORT_TOML" 2>/dev/null | grep -iE 'system_name|system_processor|toolchain_name|toolchain_version|c_standard|cxx_standard' | wc -l)
  echo "-- SELECTOR_LINE_COUNT: ${SELECTOR_LINE_COUNT}"

  if [ "$SELECTOR_LINE_COUNT" = "0" ] && [ -z "$SYSTEM_NAMES" ] && [ -z "$SYSTEM_NAME" ] && [ -z "$SYSTEM_PROCESSOR" ] && [ -z "$SYSTEM_NAME_EXCEPT" ] && [ -z "$TOOLCHAIN_NAME" ] && [ -z "$TOOLCHAIN_VERSION" ] && [ -z "$C_STANDARD" ] && [ -z "$CXX_STANDARD" ]; then
    echo "-- No selector specified => matches all platforms"
    MATCH_FOUND=true
    break
  fi

  SYSTEM_NAME_MATCH=true
  SYSTEM_PROCESSOR_MATCH=true
  TOOLCHAIN_NAME_MATCH=true
  TOOLCHAIN_VERSION_MATCH=true
  C_STANDARD_MATCH=true
  CXX_STANDARD_MATCH=true

  # Check system_names list first (takes precedence over system_name).
  if [ -n "$SYSTEM_NAMES" ]; then
    SYSTEM_NAME_MATCH=false
    for name in $SYSTEM_NAMES; do
      if [ "$name" = "$PLATFORM_SYSTEM_NAME" ]; then
        SYSTEM_NAME_MATCH=true
        break
      fi
    done
  elif [ -n "$SYSTEM_NAME" ] && [ "$SYSTEM_NAME" != "$PLATFORM_SYSTEM_NAME" ]; then
    SYSTEM_NAME_MATCH=false
  fi

  if [ -n "$SYSTEM_PROCESSOR" ] && [ "$SYSTEM_PROCESSOR" != "$PLATFORM_PROCESSOR" ]; then
    SYSTEM_PROCESSOR_MATCH=false
  fi

  # Check toolchain_name (exact match, case-insensitive; the port filters which
  # toolchains this build_config applies to).
  if [ -n "$TOOLCHAIN_NAME" ] && [ "$TOOLCHAIN_NAME" != "$PLATFORM_TOOLCHAIN_NAME" ]; then
    TOOLCHAIN_NAME_MATCH=false
  fi

  # Check toolchain_version: the port declares the minimum required version,
  # compared on the major.minor part (patch segment ignored).
  if [ -n "$TOOLCHAIN_VERSION" ]; then
    if ! version_gte "$(minor_version "$PLATFORM_TOOLCHAIN_VERSION")" "$(minor_version "$TOOLCHAIN_VERSION")"; then
      TOOLCHAIN_VERSION_MATCH=false
    fi
  fi

  # Check cxx_standard: the port declares the minimum C++ standard it needs.
  # An unset platform standard is treated as unknown, so it does not restrict.
  if [ -n "$CXX_STANDARD" ] && [ -n "$PLATFORM_CXX_STANDARD" ]; then
    if [ "$(cxx_standard_rank "$PLATFORM_CXX_STANDARD")" -lt "$(cxx_standard_rank "$CXX_STANDARD")" ]; then
      CXX_STANDARD_MATCH=false
    fi
  fi

  # Check c_standard: the port declares the minimum C standard it needs.
  # An unset platform standard is treated as unknown, so it does not restrict.
  if [ -n "$C_STANDARD" ] && [ -n "$PLATFORM_C_STANDARD" ]; then
    if [ "$(c_standard_rank "$PLATFORM_C_STANDARD")" -lt "$(c_standard_rank "$C_STANDARD")" ]; then
      C_STANDARD_MATCH=false
    fi
  fi

  echo "-- SYSTEM_NAME_MATCH=${SYSTEM_NAME_MATCH}, SYSTEM_PROCESSOR_MATCH=${SYSTEM_PROCESSOR_MATCH}, TOOLCHAIN_NAME_MATCH=${TOOLCHAIN_NAME_MATCH}, TOOLCHAIN_VERSION_MATCH=${TOOLCHAIN_VERSION_MATCH}, C_STANDARD_MATCH=${C_STANDARD_MATCH}, CXX_STANDARD_MATCH=${CXX_STANDARD_MATCH}"

  if [ "$SYSTEM_NAME_MATCH" = "true" ] && [ "$SYSTEM_PROCESSOR_MATCH" = "true" ] && [ "$TOOLCHAIN_NAME_MATCH" = "true" ] && [ "$TOOLCHAIN_VERSION_MATCH" = "true" ] && [ "$C_STANDARD_MATCH" = "true" ] && [ "$CXX_STANDARD_MATCH" = "true" ]; then
    MATCH_FOUND=true

    NAMES_DISPLAY="*"
    if [ -n "$SYSTEM_NAMES" ]; then
      NAMES_DISPLAY="$SYSTEM_NAMES"
    elif [ -n "$SYSTEM_NAME" ]; then
      NAMES_DISPLAY="$SYSTEM_NAME"
    fi
    echo "-- Match found: system_name='${NAMES_DISPLAY}', system_processor='${SYSTEM_PROCESSOR:-*}', c_standard='${C_STANDARD:-*}', cxx_standard='${CXX_STANDARD:-*}' matches platform selectors from '$PLATFORM_TOML'"
    break
  fi
done

# ================================== Verdict ================================= #

if [ "$MATCH_FOUND" = "true" ]; then
  echo "-- Platform ($PLATFORM_SYSTEM_NAME/$PLATFORM_PROCESSOR) is supported by this port"
  exit 0
else
  echo "-- Platform ($PLATFORM_SYSTEM_NAME/$PLATFORM_PROCESSOR) is NOT supported by this port"
  exit 1
fi
