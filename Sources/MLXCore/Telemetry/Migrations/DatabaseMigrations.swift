import Foundation
import GRDB

public struct DatabaseMigrations {
    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        #if DEBUG
        // Speeds up development by avoiding checking migrations that have already run
        migrator.eraseDatabaseOnSchemaChange = false
        #endif

        migrator.registerMigration("v1_initial_schema") { db in
            try db.create(table: "storage_pools") { t in
                t.column("id", .text).primaryKey()
                t.column("path", .text).notNull().unique()
                t.column("alias", .text).notNull()
                t.column("is_default", .boolean).notNull().defaults(to: false)
                t.column("created_at", .datetime).notNull()
            }

            try db.create(table: "registered_models") { t in
                t.column("id", .text).primaryKey()
                t.column("storage_pool_id", .text)
                    .notNull()
                    .references("storage_pools", onDelete: .cascade)
                t.column("relative_path", .text).notNull()
                t.column("size_bytes", .integer).notNull()
                t.column("quantization", .text)
                t.column("context_length", .integer)
                t.column("created_at", .datetime).notNull()
            }
            try db.create(index: "idx_registered_models_storage_pool_id", on: "registered_models", columns: ["storage_pool_id"])

            try db.create(table: "request_telemetry") { t in
                t.column("id", .text).primaryKey()
                t.column("timestamp", .datetime).notNull()
                t.column("model_id", .text).notNull()
                t.column("client_app", .text).notNull()
                t.column("prompt_tokens", .integer).notNull()
                t.column("completion_tokens", .integer).notNull()
                t.column("ttft_ms", .double).notNull()
                t.column("generation_tps", .double).notNull()
                t.column("total_duration_ms", .double).notNull()
                t.column("peak_memory_bytes", .integer).notNull()
                t.column("engine_type", .text).notNull()
            }
            try db.create(index: "idx_request_telemetry_timestamp", on: "request_telemetry", columns: ["timestamp"])
            try db.create(index: "idx_request_telemetry_model_id", on: "request_telemetry", columns: ["model_id"])
            try db.create(index: "idx_request_telemetry_client_app", on: "request_telemetry", columns: ["client_app"])
        }

        migrator.registerMigration("v3_chat_history") { db in
            try db.create(table: "chat_sessions") { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text).notNull()
                t.column("model_id", .text).notNull()
                t.column("temperature", .double).notNull().defaults(to: 0.7)
                t.column("top_p", .double).notNull().defaults(to: 0.9)
                t.column("max_tokens", .integer).notNull().defaults(to: 2048)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
            }
            try db.create(index: "idx_chat_sessions_updated_at", on: "chat_sessions", columns: ["updated_at"])

            try db.create(table: "chat_messages") { t in
                t.column("id", .text).primaryKey()
                t.column("session_id", .text)
                    .notNull()
                    .references("chat_sessions", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("content", .text).notNull()
                t.column("created_at", .datetime).notNull()
            }
            try db.create(index: "idx_chat_messages_session_id", on: "chat_messages", columns: ["session_id"])
            try db.create(index: "idx_chat_messages_created_at", on: "chat_messages", columns: ["created_at"])
        }

        migrator.registerMigration("v4_model_profiles_and_benchmarks") { db in
            try db.create(table: "model_profiles") { t in
                t.column("model_id", .text).primaryKey()
                t.column("preferred_engine", .text).notNull().defaults(to: "auto")
                t.column("temperature", .double).notNull().defaults(to: 0.7)
                t.column("top_p", .double).notNull().defaults(to: 0.9)
                t.column("top_k", .integer).notNull().defaults(to: 0)
                t.column("min_p", .double).notNull().defaults(to: 0.0)
                t.column("xtc_probability", .double).notNull().defaults(to: 0.0)
                t.column("xtc_threshold", .double).notNull().defaults(to: 0.1)
                t.column("max_tokens", .integer).notNull().defaults(to: 2048)
                t.column("context_length", .integer)
                t.column("repetition_penalty", .double).notNull().defaults(to: 1.0)
                t.column("repetition_context_size", .integer).notNull().defaults(to: 20)
                t.column("presence_penalty", .double).notNull().defaults(to: 0.0)
                t.column("presence_context_size", .integer).notNull().defaults(to: 20)
                t.column("frequency_penalty", .double).notNull().defaults(to: 0.0)
                t.column("frequency_context_size", .integer).notNull().defaults(to: 20)
                t.column("seed", .integer)
                t.column("stop_sequences_json", .text).notNull().defaults(to: "[]")
                t.column("system_prompt", .text).notNull().defaults(to: "")
                t.column("kv_bits", .integer)
                t.column("kv_group_size", .integer).notNull().defaults(to: 64)
                t.column("quantized_kv_start", .integer).notNull().defaults(to: 0)
                t.column("prefill_step_size", .integer).notNull().defaults(to: 2048)
                t.column("prompt_caching_enabled", .boolean).notNull().defaults(to: true)
                t.column("wired_memory_limit_enabled", .boolean).notNull().defaults(to: true)
                t.column("warmup_on_load", .boolean).notNull().defaults(to: true)
                t.column("draft_model_id", .text)
                t.column("num_draft_tokens", .integer).notNull().defaults(to: 3)
                t.column("enable_thinking", .boolean)
                t.column("updated_at", .datetime).notNull()
            }

            try db.create(table: "benchmark_runs") { t in
                t.column("id", .text).primaryKey()
                t.column("name", .text).notNull()
                t.column("suite_type", .text).notNull()
                t.column("prompt_text", .text).notNull()
                t.column("iterations", .integer).notNull()
                t.column("max_tokens", .integer).notNull()
                t.column("hardware_summary", .text).notNull()
                t.column("created_at", .datetime).notNull()
            }
            try db.create(index: "idx_benchmark_runs_created_at", on: "benchmark_runs", columns: ["created_at"])

            try db.create(table: "benchmark_results") { t in
                t.column("id", .text).primaryKey()
                t.column("run_id", .text)
                    .notNull()
                    .references("benchmark_runs", onDelete: .cascade)
                t.column("model_id", .text).notNull()
                t.column("engine_type", .text).notNull()
                t.column("profile_label", .text).notNull().defaults(to: "Default")
                t.column("config_snapshot_json", .text).notNull()
                t.column("load_time_ms", .double).notNull()
                t.column("ttft_ms", .double).notNull()
                t.column("ttft_min_ms", .double).notNull()
                t.column("ttft_max_ms", .double).notNull()
                t.column("prompt_tokens", .integer).notNull()
                t.column("prompt_eval_tps", .double).notNull()
                t.column("completion_tokens", .integer).notNull()
                t.column("generation_tps", .double).notNull()
                t.column("generation_tps_p95", .double).notNull()
                t.column("generation_tps_stddev", .double).notNull()
                t.column("end_to_end_tps", .double).notNull()
                t.column("inter_token_latency_ms", .double).notNull()
                t.column("inter_token_latency_p95_ms", .double).notNull()
                t.column("peak_memory_bytes", .integer).notNull()
                t.column("cached_prompt_tokens", .integer).notNull().defaults(to: 0)
                t.column("speculative_acceptance_rate", .double)
                t.column("llmfit_estimated_tps", .double)
                t.column("llmfit_fit_tier", .text)
                t.column("status", .text).notNull()
                t.column("error_message", .text)
                t.column("created_at", .datetime).notNull()
            }
            try db.create(index: "idx_benchmark_results_run_id", on: "benchmark_results", columns: ["run_id"])
            try db.create(index: "idx_benchmark_results_model_id", on: "benchmark_results", columns: ["model_id"])
            try db.create(index: "idx_benchmark_results_created_at", on: "benchmark_results", columns: ["created_at"])
        }

        migrator.registerMigration("v5_security_lora_and_tool_audit") { db in
            try db.alter(table: "model_profiles") { t in
                t.add(column: "adapter_path", .text)
            }

            try db.create(table: "tool_call_audit") { t in
                t.column("id", .text).primaryKey()
                t.column("timestamp", .datetime).notNull()
                t.column("client_app", .text).notNull()
                t.column("model_id", .text).notNull()
                t.column("protocol_type", .text).notNull()
                t.column("tool_name", .text).notNull()
                t.column("arguments_redacted", .text).notNull()
                t.column("was_repaired", .boolean).notNull().defaults(to: false)
                t.column("status", .text).notNull()
                t.column("duration_ms", .double).notNull().defaults(to: 0.0)
            }
            try db.create(index: "idx_tool_call_audit_timestamp", on: "tool_call_audit", columns: ["timestamp"])
            try db.create(index: "idx_tool_call_audit_client_app", on: "tool_call_audit", columns: ["client_app"])
        }

        migrator.registerMigration("v6_structured_decoding_mode") { db in
            try db.alter(table: "model_profiles") { t in
                t.add(column: "structured_decoding_mode", .text).notNull().defaults(to: "auto")
            }
        }

        migrator.registerMigration("v7_benchmark_power_metrics") { db in
            try db.alter(table: "benchmark_results") { t in
                t.add(column: "avg_power_watts", .double)
                t.add(column: "tokens_per_watt", .double)
            }
        }

        migrator.registerMigration("v8_pin_in_memory") { db in
            try db.alter(table: "model_profiles") { t in
                t.add(column: "pin_in_memory", .boolean).notNull().defaults(to: false)
            }
        }

        return migrator
    }
}

