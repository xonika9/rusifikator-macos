import Foundation
import Sparkle
import XCTest
import Observation
@testable import Rusifikator

final class UpdateErrorMappingTests: XCTestCase {
    private let genericFailure = UpdateReport.failed(
        message: "Не удалось проверить обновления. Попробуй позже."
    )

    func testAbsenceOfAnUpdateIsNotAFailure() {
        XCTAssertEqual(
            sparkleReport(.noUpdateError),
            .noUpdateFound
        )
    }

    func testUserDismissalReturnsToTheNeutralState() {
        XCTAssertEqual(
            sparkleReport(.installationCanceledError),
            .cancelledByUser
        )
        XCTAssertEqual(
            sparkleReport(.installationAuthorizeLaterError),
            .cancelledByUser
        )
    }

    func testSpecialCodesOutsideSparkleDomainAreNotTreatedAsSparkleOutcomes() {
        for code in [
            Int(SUError.noUpdateError.rawValue),
            Int(SUError.installationCanceledError.rawValue),
        ] {
            let rawDetail = "Raw system failure detail \(code)"
            let strayError = NSError(
                domain: "NSPOSIXErrorDomain",
                code: code,
                userInfo: [NSLocalizedDescriptionKey: rawDetail]
            )
            let report = UpdateErrorMapping.report(forError: strayError)
            XCTAssertEqual(report, genericFailure)
            guard case let .failed(message) = report else {
                return XCTFail("Expected a failure report")
            }
            XCTAssertFalse(message.contains(rawDetail))
            XCTAssertFalse(message.contains("\(code)"))
            XCTAssertFalse(message.lowercased().contains("error"))
        }
    }

    func testRunningFromAMountedImageIsExplainedToTheOwner() {
        guard case let .failed(message) = sparkleReport(.runningFromDiskImageError) else {
            return XCTFail("Expected a failure report")
        }
        XCTAssertTrue(message.contains("Программы"))
    }

    func testAuthenticityAndDownloadProblemsAreDistinguished() {
        XCTAssertEqual(
            sparkleReport(code: 3001),
            .failed(message: "Не удалось проверить подлинность обновления.")
        )
        XCTAssertEqual(
            sparkleReport(code: 2001),
            .failed(message: "Не удалось загрузить обновление. Проверь подключение к интернету.")
        )
    }

    func testInsecureFeedIsReportedSeparatelyFromSignatureProblems() {
        XCTAssertEqual(
            sparkleReport(.insecureFeedURLError),
            .failed(message: "Адрес обновлений должен использовать HTTPS.")
        )
    }

    func testUnknownCodesFallBackToAGenericMessage() {
        XCTAssertEqual(sparkleReport(code: 99_999), genericFailure)
    }

    func testNoMessageLeaksTechnicalDetail() {
        for code in [0, 1, 3, 1000, 1003, 1005, 2000, 3002, 4005, 5000, 12_345] {
            guard case let .failed(message) = sparkleReport(code: code) else {
                XCTFail("Expected failed update report for Sparkle error \(code)")
                continue
            }
            XCTAssertFalse(message.contains("\(code)"))
            XCTAssertFalse(message.lowercased().contains("error"))
        }
    }

    private func sparkleReport(_ error: SUError) -> UpdateReport {
        sparkleReport(code: Int(error.rawValue))
    }

    private func sparkleReport(code: Int) -> UpdateReport {
        UpdateErrorMapping.report(
            forError: NSError(
                domain: SUSparkleErrorDomain,
                code: code
            )
        )
    }
}

@MainActor
final class UpdateViewModelTests: XCTestCase {
    func testCheckMovesToCheckingAndAsksTheMechanismExactlyOnce() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()

        XCTAssertEqual(model.state, .checking)
        XCTAssertEqual(checker.checkCount, 1)
        XCTAssertFalse(model.canCheck)

        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 1)
    }

    func testDismissalReturnsToTheNeutralState() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        model.handle(.cancelledByUser)

        XCTAssertEqual(model.state, .idle)
    }

    func testFailureIsShownAndDoesNotBlockTheNextCheck() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        model.handle(.failed(message: "Не удалось проверить обновления. Попробуй позже."))

        XCTAssertEqual(
            model.state,
            .failed("Не удалось проверить обновления. Попробуй позже.")
        )
        XCTAssertTrue(model.canCheck)

        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 2)
    }

    func testCheckIsRefusedWhileTheMechanismIsBusy() {
        let checker = UpdateCheckerSpy()
        checker.canCheckForUpdates = false
        let model = makeModel(checker: checker)

        model.checkForUpdates()

        XCTAssertEqual(checker.checkCount, 0)
        XCTAssertEqual(model.state, .idle)
    }

    func testBuildWithoutAnUpdateMechanismSaysSoInsteadOfPretending() {
        let model = UpdateViewModel(
            installedVersion: "1.0",
            canonicalVersion: "1.0.0"
        )

        XCTAssertFalse(model.isAvailable)
        XCTAssertFalse(model.canCheck)

        model.checkForUpdates()
        XCTAssertEqual(model.state, .failed("Обновления недоступны в этой сборке."))
    }

    func testCycleFinishingWhileCheckingReturnsToIdle() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        model.handle(.updateCycleFinished)

        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(model.canCheck)
    }

    func testCycleEndPreservesResultsAlreadyReceived() {
        let cases: [(UpdateReport, UpdateState)] = [
            (.foundUpdate(version: "1.1", windowShown: false), .available(version: "1.1", windowShown: false)),
            (.foundUpdate(version: "1.1", windowShown: true), .available(version: "1.1", windowShown: true)),
            (.noUpdateFound, .upToDate),
            (
                .failed(message: "Не удалось проверить обновления. Попробуй позже."),
                .failed("Не удалось проверить обновления. Попробуй позже.")
            ),
        ]

        for (report, expected) in cases {
            let checker = UpdateCheckerSpy()
            let model = makeModel(checker: checker)

            model.checkForUpdates()
            model.handle(report)
            model.handle(.updateCycleFinished)

            XCTAssertEqual(model.state, expected)
            XCTAssertTrue(model.canCheck)
        }
    }

    func testCycleEndOnlyUnlocksTheNextCheckWhenUpdaterIsReady() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.checkForUpdates()
        checker.canCheckForUpdates = false
        model.handle(.availabilityChanged(false))
        model.handle(.updateCycleFinished)

        XCTAssertEqual(model.state, .idle)
        XCTAssertFalse(model.canCheck)
        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 1)

        checker.canCheckForUpdates = true
        model.handle(.availabilityChanged(true))
        XCTAssertTrue(model.canCheck)
        model.checkForUpdates()
        XCTAssertEqual(checker.checkCount, 2)
    }

    func testMechanismAvailabilityChangesAreObservedWithoutReattaching() {
        let checker = UpdateCheckerSpy()
        checker.canCheckForUpdates = false
        let model = makeModel(checker: checker)
        let observed = expectation(description: "Update button invalidated")
        withObservationTracking {
            _ = model.canCheck
        } onChange: {
            observed.fulfill()
        }
        XCTAssertFalse(model.canCheck)
        model.handle(.availabilityChanged(true))
        wait(for: [observed], timeout: 0.1)
        XCTAssertTrue(model.canCheck)
        model.handle(.availabilityChanged(false))
        XCTAssertFalse(model.canCheck)
    }

    func testInstalledVersionMentionsTheCanonicalFormOnlyWhenItDiffers() {
        let checker = UpdateCheckerSpy()
        XCTAssertEqual(
            makeModel(checker: checker).installedVersionDescription,
            "Установлена версия 1.0 (1.0.0)"
        )

        let same = UpdateViewModel(installedVersion: "26.11.22.1", canonicalVersion: "26.11.22.1")
        XCTAssertEqual(same.installedVersionDescription, "Установлена версия 26.11.22.1")
    }

    func testRefocusingPresentedUpdateKeepsAvailableStateAndButtonEnabled() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.handle(.foundUpdate(version: "1.2", windowShown: true))
        checker.isSessionInProgress = true

        model.checkForUpdates()

        XCTAssertEqual(checker.checkCount, 1)
        XCTAssertEqual(model.state, .available(version: "1.2", windowShown: true))
        XCTAssertTrue(model.canCheck)
    }

    func testSessionFinishClearsStaleAvailableStateAfterDismissOrSkip() {
        for windowShown in [false, true] {
            let checker = UpdateCheckerSpy()
            let model = makeModel(checker: checker)

            model.handle(.foundUpdate(version: "26.12.25.1", windowShown: windowShown))
            XCTAssertEqual(
                model.state,
                .available(version: "26.12.25.1", windowShown: windowShown)
            )

            model.handle(.updateSessionFinished)
            XCTAssertEqual(model.state, .idle)
            XCTAssertTrue(model.canCheck)
        }
    }

    func testSessionFinishClearsCheckingButPreservesUpToDateAndFailure() {
        let checkingSpy = UpdateCheckerSpy()
        let checkingModel = makeModel(checker: checkingSpy)
        checkingModel.checkForUpdates()
        XCTAssertEqual(checkingModel.state, .checking)
        checkingModel.handle(.updateSessionFinished)
        XCTAssertEqual(checkingModel.state, .idle)

        let upToDateSpy = UpdateCheckerSpy()
        let upToDateModel = makeModel(checker: upToDateSpy)
        upToDateModel.handle(.noUpdateFound)
        upToDateModel.handle(.updateSessionFinished)
        XCTAssertEqual(upToDateModel.state, .upToDate)

        let failedSpy = UpdateCheckerSpy()
        let failedModel = makeModel(checker: failedSpy)
        failedModel.handle(.failed(message: "Не удалось загрузить обновление."))
        failedModel.handle(.updateSessionFinished)
        XCTAssertEqual(failedModel.state, .failed("Не удалось загрузить обновление."))
    }

    func testSilentScheduledUpdateDistinguishesDeferredCopyFromPresentedWindow() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.handle(.foundUpdate(version: "26.12.25.1", windowShown: false))
        XCTAssertEqual(model.state, .available(version: "26.12.25.1", windowShown: false))
        XCTAssertEqual(model.statusDetail, "Нажми «Проверить обновления», чтобы открыть окно.")
        XCTAssertNotEqual(model.statusDetail, "Подтверди установку в окне обновления.")

        model.handle(.foundUpdate(version: "26.12.25.1", windowShown: true))
        XCTAssertEqual(model.state, .available(version: "26.12.25.1", windowShown: true))
        XCTAssertEqual(model.statusDetail, "Подтверди установку в окне обновления.")

        // A late background/didFindValidUpdate report for the same version must not
        // downgrade an already-presented update window back to deferred.
        model.handle(.foundUpdate(version: "26.12.25.1", windowShown: false))
        XCTAssertEqual(model.state, .available(version: "26.12.25.1", windowShown: true))

        model.handle(.updateSessionFinished)
        XCTAssertEqual(model.state, .idle)
        XCTAssertEqual(model.statusDetail, "Установлена версия 1.0 (1.0.0)")
    }

    func testSparkleDelegateBridgeReportsSessionFinishAndUserAttention() {
        var reports: [UpdateReport] = []
        let bridge = SparkleDelegateBridge { reports.append($0) }
        let emptyItem = SUAppcastItem.empty()

        XCTAssertTrue(bridge.supportsGentleScheduledUpdateReminders)
        XCTAssertFalse(
            bridge.standardUserDriverShouldHandleShowingScheduledUpdate(
                emptyItem,
                andInImmediateFocus: true
            )
        )

        bridge.standardUserDriverDidReceiveUserAttention(forUpdate: emptyItem)
        bridge.standardUserDriverWillFinishUpdateSession()

        XCTAssertEqual(
            reports,
            [
                .userAttentionReceived(version: emptyItem.displayVersionString),
                .updateSessionFinished,
            ]
        )
    }

    func testUserAttentionPromotesActiveDeferredUpdateBeforeDismissal() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.handle(.foundUpdate(version: "26.12.25.1", windowShown: false))
        XCTAssertEqual(model.state, .available(version: "26.12.25.1", windowShown: false))
        XCTAssertEqual(model.statusDetail, "Нажми «Проверить обновления», чтобы открыть окно.")

        model.handle(.userAttentionReceived(version: "26.12.25.1"))
        XCTAssertEqual(model.state, .available(version: "26.12.25.1", windowShown: true))
        XCTAssertEqual(model.statusDetail, "Подтверди установку в окне обновления.")

        model.handle(.cancelledByUser)
        model.handle(.updateSessionFinished)
        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(model.canCheck)
    }

    func testLateUserAttentionAfterDismissOrSkipDoesNotResurrectAvailableState() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.handle(.foundUpdate(version: "26.12.25.1", windowShown: false))
        model.handle(.cancelledByUser)
        model.handle(.updateSessionFinished)
        model.handle(.userAttentionReceived(version: "26.12.25.1"))

        XCTAssertEqual(model.state, .idle)
        XCTAssertEqual(model.statusDetail, "Установлена версия 1.0 (1.0.0)")
        XCTAssertTrue(model.canCheck)
    }

    func testUserAttentionDoesNotTransitionNonAvailableStates() {
        let preparing = UpdateViewModel(installedVersion: "1.0", canonicalVersion: "1.0.0")
        preparing.beginPreparing()
        preparing.handle(.userAttentionReceived(version: "26.12.25.1"))
        XCTAssertEqual(preparing.state, .preparing)

        let idleChecker = UpdateCheckerSpy()
        let idle = makeModel(checker: idleChecker)
        idle.handle(.userAttentionReceived(version: "26.12.25.1"))
        XCTAssertEqual(idle.state, .idle)

        let checkingChecker = UpdateCheckerSpy()
        let checking = makeModel(checker: checkingChecker)
        checking.checkForUpdates()
        XCTAssertEqual(checking.state, .checking)
        checking.handle(.userAttentionReceived(version: "26.12.25.1"))
        XCTAssertEqual(checking.state, .checking)

        let upToDateChecker = UpdateCheckerSpy()
        let upToDate = makeModel(checker: upToDateChecker)
        upToDate.handle(.noUpdateFound)
        upToDate.handle(.userAttentionReceived(version: "26.12.25.1"))
        XCTAssertEqual(upToDate.state, .upToDate)

        let failedChecker = UpdateCheckerSpy()
        let failed = makeModel(checker: failedChecker)
        failed.handle(.failed(message: "Не удалось загрузить обновление."))
        failed.handle(.userAttentionReceived(version: "26.12.25.1"))
        XCTAssertEqual(failed.state, .failed("Не удалось загрузить обновление."))
    }

    func testUserAttentionForMismatchedVersionDoesNotPromoteNewerUpdate() {
        let checker = UpdateCheckerSpy()
        let model = makeModel(checker: checker)

        model.handle(.foundUpdate(version: "26.12.26.1", windowShown: false))
        model.handle(.userAttentionReceived(version: "26.12.25.1"))
        XCTAssertEqual(model.state, .available(version: "26.12.26.1", windowShown: false))

        model.handle(.userAttentionReceived(version: "26.12.26.1"))
        XCTAssertEqual(model.state, .available(version: "26.12.26.1", windowShown: true))
    }

    private func makeModel(checker: UpdateCheckerSpy) -> UpdateViewModel {
        let model = UpdateViewModel(
            installedVersion: "1.0",
            canonicalVersion: "1.0.0"
        )
        model.attach(checker)
        return model
    }
}

@MainActor
private final class UpdateCheckerSpy: UpdateChecking {
    var canCheckForUpdates = true
    var isSessionInProgress = false
    private(set) var checkCount = 0

    func checkForUpdates() {
        checkCount += 1
    }
}
