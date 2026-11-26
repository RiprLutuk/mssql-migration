#!/usr/bin/env bash
# ==============================================================================
# Module: lib/validation.sh
# Purpose: Baseline comparisons, side-by-side diff generation, evidence reporting
# ==============================================================================

compare_rowcounts() {
    local src_csv="$1"
    local tgt_csv="$2"
    local out_csv="$3"

    mkdir -p "$(dirname "$out_csv")"
    echo "Schema,Table,Source,Target,Difference,Status" > "$out_csv"
    touch "$src_csv" "$tgt_csv"

    # ponytail: AWK side-by-side join ceiling for standard CSVs; upgrade path is SQLite join for quoted multiline names
    awk -F',' '
    FILENAME == ARGV[1] {
        gsub(/\r/, "", $0)
        if (NF >= 3 && $1 != "Schema" && $1 != "") {
            key = $1 "." $2
            src_val[key] = $3
            src_schema[key] = $1
            src_table[key] = $2
        }
        next
    }
    {
        gsub(/\r/, "", $0)
        if (NF >= 3 && $1 != "Schema" && $1 != "") {
            key = $1 "." $2
            tgt_val[key] = $3
            if (!(key in src_schema)) {
                src_schema[key] = $1
                src_table[key] = $2
            }
        }
    }
    END {
        for (k in src_schema) {
            s = (k in src_val) ? src_val[k] : "0"
            t = (k in tgt_val) ? tgt_val[k] : "0"
            diff = t - s
            status = (diff == 0 && (k in src_val) && (k in tgt_val)) ? "PASS" : "FAIL"
            printf "%s,%s,%s,%s,%s,%s\n", src_schema[k], src_table[k], s, t, diff, status
        }
    }' "$src_csv" "$tgt_csv" | sort >> "$out_csv"
}

compare_objects() {
    local src_csv="$1"
    local tgt_csv="$2"
    local out_csv="$3"

    mkdir -p "$(dirname "$out_csv")"
    echo "Schema,Object,Type,Source_Status,Target_Status,Status" > "$out_csv"
    touch "$src_csv" "$tgt_csv"

    awk -F',' '
    FILENAME == ARGV[1] {
        gsub(/\r/, "", $0)
        if (NF >= 3 && $1 != "Schema" && $1 != "") {
            key = $1 "." $2 "." $3
            src[key] = 1
            schema[key] = $1
            obj[key] = $2
            type[key] = $3
        }
        next
    }
    {
        gsub(/\r/, "", $0)
        if (NF >= 3 && $1 != "Schema" && $1 != "") {
            key = $1 "." $2 "." $3
            tgt[key] = 1
            if (!(key in schema)) {
                schema[key] = $1
                obj[key] = $2
                type[key] = $3
            }
        }
    }
    END {
        for (k in schema) {
            s_stat = (k in src) ? "EXISTS" : "MISSING"
            t_stat = (k in tgt) ? "EXISTS" : "MISSING"
            status = (s_stat == "EXISTS" && t_stat == "EXISTS") ? "PASS" : "FAIL"
            printf "%s,%s,%s,%s,%s,%s\n", schema[k], obj[k], type[k], s_stat, t_stat, status
        }
    }' "$src_csv" "$tgt_csv" | sort >> "$out_csv"
}

compare_logins() {
    local src_csv="$1"
    local tgt_csv="$2"
    local out_csv="$3"

    mkdir -p "$(dirname "$out_csv")"
    echo "LoginName,Type,Source_Disabled,Target_Disabled,Status" > "$out_csv"
    touch "$src_csv" "$tgt_csv"

    awk -F',' '
    FILENAME == ARGV[1] {
        gsub(/\r/, "", $0)
        if (NF >= 2 && $1 != "LoginName" && $1 != "") {
            key = $1
            src_type[key] = $2
            src_dis[key] = (NF >= 3) ? $3 : "0"
            logins[key] = 1
        }
        next
    }
    {
        gsub(/\r/, "", $0)
        if (NF >= 2 && $1 != "LoginName" && $1 != "") {
            key = $1
            tgt_type[key] = $2
            tgt_dis[key] = (NF >= 3) ? $3 : "0"
            logins[key] = 1
        }
    }
    END {
        for (l in logins) {
            s_dis = (l in src_dis) ? src_dis[l] : "MISSING"
            t_dis = (l in tgt_dis) ? tgt_dis[l] : "MISSING"
            type = (l in src_type) ? src_type[l] : ((l in tgt_type) ? tgt_type[l] : "UNKNOWN")
            status = (s_dis != "MISSING" && t_dis != "MISSING") ? "PASS" : "FAIL"
            printf "%s,%s,%s,%s,%s\n", l, type, s_dis, t_dis, status
        }
    }' "$src_csv" "$tgt_csv" | sort >> "$out_csv"
}

render_diff_summary() {
    local comp_csv="$1"
    local title="$2"
    local out_txt="$3"

    echo "================================================================================" >> "$out_txt"
    echo "$title" >> "$out_txt"
    echo "================================================================================" >> "$out_txt"

    if [[ ! -f "$comp_csv" ]]; then
        echo "Comparison file not found: $comp_csv" >> "$out_txt"
        return
    fi

    local pass_count fail_count
    pass_count=$(grep -c ",PASS$" "$comp_csv" 2>/dev/null || true)
    fail_count=$(grep -c ",FAIL$" "$comp_csv" 2>/dev/null || true)
    pass_count="${pass_count:-0}"
    fail_count="${fail_count:-0}"

    echo "SUMMARY: PASS: $pass_count | FAIL: $fail_count" >> "$out_txt"
    echo "--------------------------------------------------------------------------------" >> "$out_txt"

    column -s, -t < "$comp_csv" | head -n 50 >> "$out_txt" 2>/dev/null || cat "$comp_csv" >> "$out_txt"
    if [[ $(wc -l < "$comp_csv") -gt 50 ]]; then
        echo "... [Additional rows omitted in summary, see $(basename "$comp_csv")]" >> "$out_txt"
    fi
    echo "" >> "$out_txt"
}

generate_migration_summary() {
    local db_name="${1:-ALL}"
    local duration="$2"
    local overall_status="$3"
    local summary_file="${EVIDENCE_DIR}/migration_summary.txt"

    {
        echo "================================================================================"
        echo "SQL SERVER MIGRATION EXECUTION SUMMARY"
        echo "================================================================================"
        echo "Execution Timestamp : $(date '+%Y-%m-%d %H:%M:%S')"
        echo "Scope / Database    : $db_name"
        echo "Source Host         : $SOURCE_HOST:$SOURCE_PORT"
        echo "Target Host         : $TARGET_HOST:$TARGET_PORT"
        echo "Total Duration      : $duration"
        echo "Overall Status      : $overall_status"
        echo "--------------------------------------------------------------------------------"
        echo "Evidence Files Generated in: $EVIDENCE_DIR"
        ls -la "$EVIDENCE_DIR" | grep -v 'total'
        echo "--------------------------------------------------------------------------------"
        if [[ -f "${EVIDENCE_DIR}/manual_actions.txt" && -s "${EVIDENCE_DIR}/manual_actions.txt" ]]; then
            echo "ACTION REQUIRED: Please review ${EVIDENCE_DIR}/manual_actions.txt"
        else
            echo "No manual blocker items identified."
        fi
        echo "================================================================================"
    } > "$summary_file"

    cat "$summary_file"
}
