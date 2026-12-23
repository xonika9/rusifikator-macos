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
            (.foundUpdate(version: "1.1"), .available(version: "1.1")),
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

        model.handle(.foundUpdate(version: "1.2"))
        checker.isSessionInProgress = true

        model.checkForUpdates()

        XCTAssertEqual(checker.checkCount, 1)
        XCTAssertEqual(model.state, .available(version: "1.2"))
        XCTAssertTrue(model.canCheck)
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
