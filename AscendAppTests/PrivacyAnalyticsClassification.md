# Analytics Privacy Classification

Adding or renaming any analytics user property or event parameter requires updating this mapping and `AscendApp/PrivacyInfo.xcprivacy` in the same change.

Everything listed here reaches Firebase Analytics and Mixpanel.
Mixpanel receives it after `identify` and Firebase Analytics after `setUserID`, so every data type below is declared **Linked to the user** and **non-tracking**, and every one of them carries the Analytics purpose in the manifest.
`AscendAppTests/PrivacyManifestTests.swift` pins those manifest flags, and it fails on any literally named user property that is not classified in its `analyticsAttributes` list.
Event parameters are not scanned, which is why they are inventoried here.

## User properties

| Data type | Properties |
| --- | --- |
| Other Data Types | `notifications_choice`, `email_opt_in` (the v3 primer's email box, a boolean) |
| Product Interaction | `onboarding_complete`, `notifications_inputted` |

The post-sign-in questions of 1.2 and earlier also set `profile_weight_group`, `profile_country`, `profile_gender`, `profile_age_group`, the survey answers, `goal_*` and `first_climb_*` as user properties.
No build sets them now, and `PrivacyInfo.xcprivacy` keeps declaring their data types because those builds remain installed.

## Event parameters

| Data type | Parameters | Call sites |
| --- | --- | --- |
| Health | `body_weight_filter` | The leaderboard body-weight band on every `leaderboard_filter_*` event |
| Coarse Location | `location_filter` | The leaderboard location filter |
| Fitness | `session_type`, `goal_kind`, `stop_reason`, `duration_bucket`, `steps_bucket`, `progress_bucket`, `target_duration_bucket`, `target_steps_bucket`, `correction_count_bucket`, `had_step_corrections`, `tracking_unavailable_bucket`, `interval_count_bucket`, `difficulty_bucket`, `has_default_weights`, `rank_bucket`, `rank_total_bucket`, `climb_steps_bucket` | Banded workout, Live Climb, and routine measurements (`just_climb_*`, `routine_*`, `live_climb_attempt_*`). Continuous values are always bucketed before they are logged |
| Fitness | `target_days` | The v3 weekly target answer on `onboarding_question_answered` (`question_id=weekly_target`): an integer 1 to 7 |
| Fitness | `entered_as`, `counts_on_leaderboards`, `optional_field_count`, `used_same_as_last`, `changed_date` | `workout_logged` (`WorkoutSessionAnalyticsEvent`), one per climb typed in on the Log a climb screen. `entered_as` is `steps` or `floors`, the rest are booleans or a bucketed count, and the duration and steps ride the same `duration_bucket` and `steps_bucket` bands every other workout event uses - the raw numbers a climber reads off a console are never logged |
| Fitness | `headphone_family_at_start`, `headphone_output_connected_at_start`, `motion_capable_headphone_connected_at_start`, `headphone_family_at_save`, `headphone_output_connected_at_save`, `motion_capable_headphone_connected_at_save`, `headphone_changed_during_climb`, `headphone_motion_data_flowed`, `app_steps_bucket`, `machine_steps_bucket`, `discrepancy_abs_bucket`, `discrepancy_percent_bucket` | `WorkoutStepAccuracyAnalyticsEvent` (`step_accuracy_telemetry_recorded`, `step_accuracy_calibration_submitted`, `step_accuracy_calibration_skipped`). Captured at both recording-start and save time, since a save-time-only read misattributes a climb where headphones disconnected or switched mid-climb. `headphone_family_at_*` is the bounded `HeadphoneFamily` bucket (`airpods_pro`/`airpods_max`/`airpods`/`beats`/`other`/`unknown`/`none`), never the raw device name - the raw name is persisted only with the climb record, never as an analytics parameter |
| Purchase History | `placement`, `paywall_identifier`, `paywall_name`, `presented_by`, `is_free_trial_available`, `presentation_id`, `presentation_source_type`, `primary_product_id`, `product_id`, `transaction_type`, `restore_type`, `error_type`, `dismiss_reason`, `entitlement_id`, `entitlement_active`, `outcome` | `paywall_*` and `revenuecat_*` events built by `PaywallAnalyticsEvent`, plus `onboarding_paywall_reached` |
| Other Data Types | `email_opt_in` (on the v3 notifications `onboarding_question_answered`), `has_photo`, `has_name`, `has_gender`, `has_birthday`, `has_height`, `has_weight` (v3 climber card: booleans for which fields were filled, never their values), `climb_id`, `climb_name`, `climb_tier`, `climb_category`, `routine_id`, `routine_source`, `template_id`, `age_group`, `status` | Climb and routine content identifiers and the leaderboard age band |
| Product Interaction | `screen_id`, `step_id`, `from_step`, `flow_id`, `flow_version`, `segment_id`, `step_index`, `step_count`, `resume`, `completion_reason`, `action_id`, `next_step_id`, `entry`, `input_type`, `selection_type`, `answer_index`, `has_answer`, `viewed`, `completed`, `question_id`, `provider`, `source`, `entry_point`, `surface`, `home_state`, `action_state`, `can_start`, `blocked_reason`, `total_climbs_bucket`, `filter_group`, `filter_type`, `metric`, `time_frame`, `active_filter_count`, `has_active_filters`, `session_id`, `session_type`, `root_route`, `auth_state`, `screen_name`, `screen_class`, `src` | Navigation, funnel position, interaction shape, and bounded app-session context across every feature. `screen_name` and `screen_class` ride the one `screen_view` event and come from the bounded `TelemetryScreenName` catalog, so they are route labels rather than anything the climber typed. `src` rides `go_link_opened` and is the bounded `GoLink.Source` tag naming which email or social bio carried the link, never the text a URL supplied |
| Product Interaction | `share_source`, `action`, `content_type`, `card_layout`, `card_background`, `sticker_kind`, `sticker_scope`, `edit_type`, `edit_value`, `edit_count_bucket`, `edited_background`, `edited_photo`, `edited_font`, `edited_accent`, `edited_stat`, `edited_best_effort`, `edited_reset`, `edited_sticker_font`, `edited_sticker_color`, `edited_sticker_shadow`, `destination`, `outcome` | The share funnel built by `ShareSheetAnalyticsEvent` (`share_composer_open`, `share_card_select`, `share_card_edit`, `live_climb_share_action_tap`, `live_climb_share_activity_done`). Every value is a closed enum, a boolean or a bucketed count: a card names its layout and background kind, never the tile or photo, and `edit_value` is a member of a bounded set, never a figure, a name or a photograph |
| Other Diagnostic Data | `app_environment`, `build_config`, `app_version`, `build_number`, `first_open_app_version`, `first_open_build_number` | The `TelemetryEnvelope` the facade attaches to every event and every screen view, plus the build metadata captured at the installation's first open. Build metadata only - it carries no user information |
| Other Diagnostic Data | `holds_sandbox_entitlement`, `storekit_receipt_name` | The StoreKit environment pair `StoreKitEnvironmentDiagnostics` merges onto every typed `PaywallAnalyticsEvent` and onto raw `paywall_error`, `paywall_skipped`, and `paywall_reached` records through `PaywallAnalyticsEvent.diagnosticRecord`. A boolean about the running install and the receipt file name iOS handed it (`sandboxReceipt`, `receipt`, or `none`) - device environment facts that name no product, price, account, or purchase, which is why they are Diagnostic rather than Purchase History |
| Other Diagnostic Data | `gate_attempt_id`, `restore_attempt_id`, `restore_source`, `provider_outcome`, `recovery_path`, `recovery_reason`, `identity_match` | Gate and restore events use bounded app-generated correlation identifiers so one start can join to exactly one terminal without logging a Firebase uid or identity revision. Restore source, recovery path, recovery reason, provider outcome, and identity match are closed enums or booleans. They never include raw provider errors, receipt contents, products, or prices |
| Other Diagnostic Data | `reason` on `paywall_skipped` and `onboarding_auth_failed`, `error_type` on `paywall_error`, `expected_offering_id`, `has_expected_offering`, `missing_product_count` | `paywall_skipped.reason` is a value from the closed `SuperwallSkipReasonCategory` set, never `String(describing:)` output. `paywall_error.error_type` is the fixed `presentation_error` category. The remaining fields describe the bounded RevenueCat catalog audit in `RevenueCatEntitlementService` |
| Other Diagnostic Data | `trigger`, `cache_mode`, `free_bytes`, `important_free_bytes` | `firestore_low_disk_mode` (`FirestoreDiskAnalyticsEvent`), emitted once when the volume is under the low-disk floor at launch and once on the first operation a persistent-cache process refuses because the volume is at the floor. `trigger` and `cache_mode` are closed enums; the two byte counts are the device volume's free space as `statfs` and Apple's important-usage figure report it. Device storage facts only - no file names, no account, nothing about another climber |
| Other Diagnostic Data | `app_build_version`, `os_version`, `device_type`, `period_start_unix`, `period_end_unix`, `exception_type`, `exception_code`, `signal`, `termination_reason`, `has_virtual_memory_region_info`, `has_exception_reason`, `exception_name`, `exception_class`, `exception_message`, `fingerprint` | `app_crash_diagnostic` (`AppCrashDiagnosticSummary`), one per `MXCrashDiagnostic` iOS hands the app on the launch after a crash. The build, OS and device model come from the diagnostic's own metadata; the exception numbers and the signal are integers; `termination_reason` and `exception_message` are the system's text about the crash, bounded to 100 characters, and `fingerprint` is a SHA-256 of those same facts. It describes the process that died - no account, no climb, nothing about another climber |
| Other Diagnostic Data | `failure_kind`, `error_domain`, `error_code`, `underlying_domain`, `underlying_code`, `underlying_chain`, `apple_error_name`, `sheet_presented`, `ms_to_result`, `scene_state`, `app_state`, `attempt_number` | `onboarding_auth_failed` (and the same tags on the Sentry event), one per failed or cancelled Sign in with Apple, Google or Firebase attempt. `failure_kind` and `apple_error_name` are closed enums; `error_domain`, `underlying_domain` and `underlying_chain` (`domain:code` pairs joined by `>`) are OS or SDK error domains with their integer codes, never message text; `sheet_presented` is a boolean for whether the app lost the foreground to Apple's sheet; `ms_to_result` and `attempt_number` are integers; `scene_state` and `app_state` are the UIKit activation states. They describe the attempt, not the climber - no name, email, token or Apple user id - and exist so a refusal from Apple's own test devices can be told from a customer's |
| Other Diagnostic Data | `failure_class`, `error_domain`, `error_code`, `forced`, `retry_recovered`, `access_reconcile_attempted`, `resolution`, `network`, `launch_age`, `foreground_age` | `leaderboard_refresh_failed`, emitted when a leaderboard load did not get the server's standings on the first ask. Closed enums, booleans, an `NSError` domain and integer code, the kind of network link (`wifi`, `cellular`, `wired`, `other`, `none`), and two banded process ages. It never carries error text, a network name, an address, or anything about another climber; its `metric` and `time_frame` are the same board selectors `leaderboard_viewed` already sends |

## Superwall event relay

`SuperwallEventRelay` forwards a fixed set of Superwall SDK events to analytics through the telemetry facade, from `SuperwallPaywallPresenter.handleSuperwallEvent`.

| Data type | Events | Properties |
| --- | --- | --- |
| Purchase History | `sw_paywall_open`, `sw_paywall_close`, `sw_paywall_decline`, `sw_transaction_start`, `sw_transaction_complete`, `sw_transaction_fail`, `sw_transaction_abandon`, `sw_transaction_restore` | `paywall_name`, `paywall_identifier`, `placement`, `product_id`, `presentation_id`, and only while a v3 onboarding pass is active `flow_version`, `origin_placement` (the placement Ascend registered) and `source` |

Those properties are an allowlist and name a paywall, a product, a presentation and the onboarding pass that led there, never a person.
Every other SDK param is dropped, including `app_transaction_id`.

## Parameters whose classification depends on the call site

- `selected_value` on `leaderboard_filter_changed` is **Health** when `filter_type` is `body_weight`, **Other Data Types** when it is `age_group`, and **Coarse Location** when it is `location`.
- `answer_id` and `answer_count` on `onboarding_question_answered` are **Fitness** for the `stair_stepper_baseline`, `exercise_level`, `goal`, `motivation`, `plan`, `usual_climb` and `weekly_target` questions, and **Other Data Types** for the `notifications`, `first_climb`, `climber_card`, `claim_city` and `health_permission` questions. The v3 `claim_city` answer is `claimed` or `skipped` and never the city.
- `outcome` is **Fitness** on `live_climb_attempt_saved`, **Purchase History** on every `revenuecat_purchase_*` and `revenuecat_restore_*` terminal event, and **Product Interaction** on `live_climb_share_activity_done`.
- `session_type` is **Fitness** on workout and routine events, and **Product Interaction** on `app_session_started`.
- `entitlement_active` is **Purchase History**, and it is logged only where the entitlement answer was actually resolved: `revenuecat_purchase_completed`, `revenuecat_restore_completed`, and `revenuecat_restore_not_found`. `revenuecat_restore_failed` omits it deliberately - an unresolved restore is not evidence of a lapsed subscription.
- `error_type` on every `revenuecat_purchase_failed`, `revenuecat_restore_failed` and `paywall_transaction_failed` is a **Purchase History** value drawn from the closed `RevenueCatAnalyticsErrorType` set. It is never raw error text, so it stays low-cardinality and carries no vendor or account detail.
- `reason` is **Other Diagnostic Data** on `paywall_skipped`, where it is one of `holdout`, `no_rule_match`, `frequency_capped`, `placement_disabled`, or `unknown`, and on `onboarding_auth_failed`, where it carries an SDK-authored string rather than a user choice.

## Restore event contract

Every caller creates one `restore_attempt_id` and emits one `revenuecat_restore_started` plus exactly one of `revenuecat_restore_completed`, `revenuecat_restore_not_found`, or `revenuecat_restore_failed` with the same identifier.
An account switch can privacy-refuse delivery of the old attempt's terminal after the feature settles it, because dropping that stale terminal is safer than attaching it to the new account.
The common fields are `restore_attempt_id`, `placement`, `restore_source`, and `recovery_path`, with optional `gate_attempt_id` and `presentation_id` when the attempt belongs to those surfaces.
Terminals add `identity_match` and `outcome`.
Completed and not-found terminals add `entitlement_id` and the resolved `entitlement_active` boolean.
Failed terminals add the bounded `error_type` and deliberately omit `entitlement_active`, because an unavailable answer is not evidence that access is inactive.

## What deliberately does not reach analytics

`AppDiagnosticsRecorder` mirrors `diagnostic:*` events with `destinations: [.crashlytics]` only, so their `error`, `reason`, `diagnostic_id`, and `diagnostic_level` details are Crash Data and Performance Data, not Analytics.
The telemetry console probe in `TelemetryConsoleView` (`probe_id`, `sent_at_unix`) is DEBUG-only and never ships.
Raw user input, email, birth dates, exact body measurements, and exact locations are never logged as a property or a parameter; bucket a continuous value before it becomes either.
Firebase UID is used only as internal account-ownership metadata for synchronous telemetry delivery and is never added to event or screen parameters.

The post-sign-in questions of 1.2 and earlier also sent `profile_height_group`, `profile_weight_group`, `profile_country`, `profile_gender`, `profile_age_group`, `measurement_system` and `selection_method` on `onboarding_screen_completed`.
No build sends them now.
