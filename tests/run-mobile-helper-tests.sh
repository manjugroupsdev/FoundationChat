#!/bin/bash
# Pure Swift regressions only. No app launch, real network or production data.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v swiftc >/dev/null && [ -f "$HOME/.local/share/swiftly/env.sh" ]; then
    . "$HOME/.local/share/swiftly/env.sh"
fi
OUT=$(mktemp -d)
RUNS=0
trap 'rm -f "$OUT"/*; rmdir "$OUT"' EXIT
run() {
    local test="$1"
    shift
    swiftc -parse-as-library "$@" "tests/$test.swift" -o "$OUT/$test"
    if command -v timeout >/dev/null; then
        timeout 60 "$OUT/$test"
    else
        "$OUT/$test"
    fi
    RUNS=$((RUNS + 1))
}
run HRAttendanceReadSharingTests FoundationChat/Services/HRAttendanceReadSharing.swift
run AttendanceReadBatchTests FoundationChat/Services/AttendanceReadBatch.swift
run LocationReadOperationTests FoundationChat/Services/LocationReadOperation.swift
run SessionReadAdmissionTests FoundationChat/Services/SessionReadAdmission.swift
run ScreenReadRefreshTests FoundationChat/Services/ScreenReadRefreshPolicy.swift
run ChatPollingBackoffTests FoundationChat/Services/ChatPollingBackoff.swift
run SessionInvalidationBoundaryTests FoundationChat/Auth/SessionInvalidationBus.swift
run MobileTelemetryBoundaryTests FoundationChat/Auth/SessionInvalidationBus.swift
run MMSRequestTransportTests FoundationChat/Services/MMSRequestTransport.swift tests/NetworkTestSupport.swift
run MobileTelemetryPolicyTests FoundationChat/Services/MobileTelemetryPolicy.swift FoundationChat/Services/MobilePostHogConfig.swift
run MobileTelemetryTransportTests FoundationChat/Services/MobileTelemetryTransport.swift FoundationChat/Services/MobileTelemetryPolicy.swift FoundationChat/Services/MobilePostHogConfig.swift
run AttendanceFailureTests FoundationChat/Services/AttendanceFailure.swift
run AttendanceTimingTests FoundationChat/Services/AttendanceTiming.swift
run AttendanceSessionRulesTests FoundationChat/Services/AttendanceSessionRules.swift
run AttendancePunchLogReadTests FoundationChat/Services/AttendancePunchLogRead.swift
run HRPagedFeedTests FoundationChat/Services/HRPagedFeed.swift
run HRRequestAccessTests FoundationChat/Services/HRRequestAccess.swift FoundationChat/Services/HRApplyAvailability.swift
run HRApplicationDayRulesTests FoundationChat/Services/HRApplicationDayRules.swift
run PermissionLimitMessageTests FoundationChat/Services/PermissionLimitMessage.swift
# HRApplicationSupport/shift tests depend on app-only HR/Floater types; those
# sources are checked in the full SDK build, not replaced with test stubs here.
run LoanDocumentUploadPolicyTests FoundationChat/Services/LoanDocumentUploadPolicy.swift
run SiteVisitStaffRulesTests FoundationChat/Services/SiteVisitStaffRules.swift
run CachedDateFormattersTests FoundationChat/Utilities/CachedDateFormatters.swift
run AdaptiveColorRulesTests FoundationChat/Utilities/AdaptiveColorRules.swift
run OtpCodeInputTests FoundationChat/Views/Auth/OtpCodeInput.swift
run CpSavedDecisionTests FoundationChat/Utilities/CpOutcomePolicy.swift
run SiteVisitDraftPolicyTests FoundationChat/Services/SiteVisitDraftPolicy.swift FoundationChat/Services/SiteVisitStaffRules.swift
run RequiredReasonTests FoundationChat/Services/RequiredReason.swift
run SvCpFlowRulesTests FoundationChat/Utilities/SvCpFlowRules.swift
run CpStaffTrackRulesTests FoundationChat/Services/CpStaffTrackRules.swift
run SvApprovalLoadRulesTests FoundationChat/Services/SvApprovalLoadRules.swift
run CpListBusyRulesTests FoundationChat/Services/CpListBusyRules.swift
run PunchPlaceLabelTests FoundationChat/Services/PunchPlaceLabel.swift
run SvFlowRulesTests FoundationChat/Utilities/SvFlowRules.swift
run BookingLayoutRulesTests FoundationChat/Utilities/BookingLayoutRules.swift
run BookingSourceRulesTests FoundationChat/Utilities/BookingSourceRules.swift
run SvAnalysisRulesTests FoundationChat/Utilities/SvAnalysisRules.swift
run DictationTranscriptTests FoundationChat/Services/VisitAudio/DictationTranscript.swift
run LensSelfEnrollRulesTests FoundationChat/Services/LensSelfEnrollRules.swift
run LensFaceChoiceTests FoundationChat/Services/LensFaceChoice.swift FoundationChat/Services/LensUploadOutcome.swift
echo "All $RUNS standalone mobile helper harnesses passed. Not a native archive or iPhone UI test."
