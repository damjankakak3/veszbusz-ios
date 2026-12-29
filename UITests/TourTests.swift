import XCTest

/// Walks through the app with live data and keeps a picture of every screen.
/// Pictures go to the folder in TEST_RUNNER_SHOTS when it is set.
@MainActor
final class TourTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        app = XCUIApplication()
        // UserDefaults reads launch arguments; the value is JSON "[true]" as data.
        app.launchArguments = ["-onboarding_completed", "<5b747275655d>"]
        if name.contains("Dark") { app.launchArguments += ["-theme_mode", "<5b226461726b225d>"] }
        addUIInterruptionMonitor(withDescription: "permission") { alert in
            for title in ["Allow While Using App", "Allow", "Open", "Megnyitás"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
    }

    private func shoot(_ name: String) {
        let picture = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SHOTS"] {
            try? picture.pngRepresentation.write(to: URL(filePath: folder).appending(path: "\(name).png"))
        }
    }

    /// The button that leaves an open search field.
    private var searchClose: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label IN {'Close', 'close', 'Bezárás', 'Cancel', 'Mégsem'}")).firstMatch
    }

    private func closeSearch() { if searchClose.exists { searchClose.tap() } }

    private func tab(_ name: String) {
        // The search field can cover the bar; closing it brings the tabs back.
        if !app.tabBars.buttons[name].firstMatch.isHittable { closeSearch() }
        // Scrolled down, the bar shrinks to the tab it is on.
        for _ in 0..<3 where !app.tabBars.buttons[name].firstMatch.exists { app.swipeDown() }
        if app.tabBars.buttons[name].firstMatch.exists { app.tabBars.buttons[name].firstMatch.tap() } else { app.buttons[name].firstMatch.tap() }
    }

    @discardableResult
    private func tap(_ element: XCUIElement, wait: Double = 10) -> Bool {
        guard element.waitForExistence(timeout: wait) else {
            XCTFail("\(element) is missing")
            shoot("missing-\(name.filter(\.isLetter))")
            return false
        }
        element.tap()
        return true
    }

    /// Under the question about notifications or Live Activities, in the language of the phone.
    private var allowButton: XCUIElement {
        XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons
            .matching(NSPredicate(format: "label == 'Allow' OR label == 'Engedélyezés'")).firstMatch
    }

    /// Answers the system's questions without a tap on the app: in its middle is the grabber of the ride's panel.
    private func allow() {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for words in ["label == 'Allow While Using App' OR label CONTAINS 'használat'", "label == 'Allow' OR label == 'Engedélyezés'"] {
            let button = system.buttons.matching(NSPredicate(format: words)).firstMatch
            if button.waitForExistence(timeout: 5) { button.tap() }
        }
    }

    /// Rows are buttons; section headers count as cells too, so rows go by their words.
    private func row(_ words: String, _ index: Int = 0) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).element(boundBy: index)
    }

    private func text(_ start: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    /// A stop out of the recent searches opens, and the list is there again after it.
    func testRecentSearch() {
        app.launch()
        tab("Keresés")
        let field = app.searchFields.firstMatch
        guard tap(field) else { return }
        field.typeText("Astoria")
        guard tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Astoria M' AND label CONTAINS 'felé'")).firstMatch) else { return }
        sleep(2)
        back()
        closeSearch()
        tab("Keresés")
        XCTAssertTrue(app.staticTexts["Legutóbbi keresések"].waitForExistence(timeout: 5))
        XCTAssertTrue(tap(row("Astoria M")))
        XCTAssertTrue(app.navigationBars.buttons["Kedvencekhez adás"].waitForExistence(timeout: 5))
        shoot("recent-stop")
        back()
        XCTAssertTrue(app.staticTexts["Legutóbbi keresések"].waitForExistence(timeout: 5))
    }

    func testSearchStopAndTrip() {
        app.launch()
        tab("Keresés")
        let field = app.searchFields.firstMatch
        guard tap(field) else { return }
        field.typeText("Blaha")
        sleep(4)
        shoot("search")
        // The tram 6 goes all night, so there is always something to open.
        guard tap(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Blaha Lujza tér M' AND label CONTAINS 'Móricz Zsigmond körtér'")).firstMatch) else { return }
        sleep(4)
        shoot("stop")
        if app.navigationBars.buttons["Kedvencekhez adás"].exists { app.navigationBars.buttons["Kedvencekhez adás"].tap() }
        if tap(row("perc"), wait: 3) {
            sleep(5)
            shoot("trip")
            app.swipeUp()
            sleep(1)
            shoot("trip-scrolled")
            // A stop of the trip leads on to what leaves from there.
            let stops = app.buttons.matching(NSPredicate(format: "label MATCHES '.*[0-9]{1,2}:[0-9]{2}.*' AND NOT label CONTAINS 'perc'"))
            if let next = stops.allElementsBoundByIndex.last(where: \.isHittable) {
                next.tap()
                sleep(4)
                shoot("trip-stop")
            }
        }
        tab("Kezdőlap")
        sleep(4)
        shoot("home")
    }

    /// Lines by number: in the search and for getting on.
    func testLineNumbers() {
        app.launch()
        tab("Keresés")
        let field = app.searchFields.firstMatch
        guard tap(field) else { return }
        field.typeText("4-6")
        XCTAssertTrue(row("Villamos", 1).waitForExistence(timeout: 10))
        shoot("numbers-search")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "72")
        if tap(row("Troli")) {
            sleep(5)
            shoot("numbers-line")
            app.swipeUp()
            sleep(1)
            shoot("numbers-line-more")
        }
        app.terminate()
        app.launch()
        tab("Úton")
        guard tap(row("Járatszám megadása")) else { return }
        let number = app.searchFields.firstMatch
        guard tap(number) else { return }
        shoot("numbers-keyboard")
        number.typeText("4-6")
        XCTAssertTrue(row("Villamos", 1).waitForExistence(timeout: 10))
        shoot("numbers-ride")
        number.typeText("-9999")
        sleep(3)
        shoot("numbers-none")
    }

    /// From a whole square to one of its departures, and on board from there.
    func testSquareAndFollow() {
        app.launchEnvironment["SCREEN"] = "square"
        app.launch()
        sleep(6)
        shoot("square")
        let news = app.buttons.matching(NSPredicate(format: "label CONTAINS 'járatinformáció' OR label CONTAINS 'akadálymentesen' OR label CONTAINS 'változás'")).firstMatch
        if news.waitForExistence(timeout: 3) {
            news.tap()
            sleep(1)
            shoot("square-news")
            let more = app.links["További információ"].firstMatch
            if more.waitForExistence(timeout: 2) {
                more.tap()
                sleep(5)
                shoot("square-news-page")
                // Before iOS 26 the page belongs to Safari.
                if #available(iOS 26, *) { XCTAssertEqual(app.state, .runningForeground) }
            }
        }
        app.terminate()
        app.launchEnvironment["SCREEN"] = "squaretrip"
        app.launch()
        guard tap(app.buttons["Követés indítása"].firstMatch, wait: 20) else { return }
        shoot("squaretrip-starting")
        sleep(5)
        allow()
        sleep(1)
        shoot("squaretrip-followed")
        XCTAssertTrue(text("Következő").waitForExistence(timeout: 5))
    }

    /// Folding a ride away takes its panel along every time, also while the page is still opening,
    /// and the ride can be ended after that.
    func testFoldRide() {
        app.launchEnvironment["SCREEN"] = "trip"
        app.launch()
        guard tap(app.buttons["Követés indítása"].firstMatch, wait: 20) else { return }
        allow()
        let panel = text("Hátralévő"), fold = app.buttons["Követés összecsukása"].firstMatch
        for round in 1...8 {
            guard fold.waitForExistence(timeout: 10) else { return XCTFail("not open in round \(round)") }
            if round % 2 == 0 { sleep(2) }
            fold.tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 4), "the panel stayed in round \(round)")
            shoot("fold-\(round)")
            if round == 1 { tab("Úton") }
            guard tap(app.buttons["Megnyitás"].firstMatch) else { return }
        }
        XCTAssertTrue(panel.waitForExistence(timeout: 10))
        tap(app.buttons["Követés befejezése"].firstMatch)
        sleep(1)
        app.buttons.matching(NSPredicate(format: "label == 'Követés befejezése'")).allElementsBoundByIndex.last { $0.isHittable }?.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 4))
        sleep(1)
        XCTAssertFalse(app.buttons["Megnyitás"].exists)
        shoot("fold-ended")
    }

    /// The ride's panel goes where it is pulled, and the page behind it stays open.
    func testRidePanel() {
        app.launchEnvironment["SCREEN"] = "riding"
        app.launch()
        let grabber = app.descendants(matching: .any)["Panel magassága"].firstMatch, title = text("Hátralévő")
        guard grabber.waitForExistence(timeout: 25) else { return XCTFail("no panel") }
        allow()
        func pull(_ element: XCUIElement, by points: CGFloat) {
            let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: points)), withVelocity: .default, thenHoldForDuration: 0.1)
            sleep(2)
        }
        shoot("panel-middle")
        pull(grabber, by: -330)
        XCTAssertEqual(grabber.value as? String, "teljesen nyitva")
        XCTAssertTrue(app.buttons["Követés összecsukása"].firstMatch.isHittable)
        shoot("panel-high")
        // Taken by its numbers it comes down as well, and goes up again.
        pull(title, by: 330)
        XCTAssertEqual(grabber.value as? String, "félig nyitva")
        pull(title, by: -330)
        XCTAssertEqual(grabber.value as? String, "teljesen nyitva")
        pull(grabber, by: 560)
        XCTAssertEqual(grabber.value as? String, "alacsony")
        shoot("panel-low")
        pull(grabber, by: -150)
        XCTAssertEqual(grabber.value as? String, "félig nyitva")
        XCTAssertTrue(app.buttons["Követés összecsukása"].firstMatch.isHittable)
        shoot("panel-again")
        // The map stays with the vehicle through all that, and goes back to it after a look around.
        XCTAssertTrue(app.buttons["Teljes útvonal"].firstMatch.exists)
        let map = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        map.press(forDuration: 0.05, thenDragTo: map.withOffset(CGVector(dx: 0, dy: 180)), withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["Jármű követése"].firstMatch.waitForExistence(timeout: 3))
        shoot("map-moved")
        XCTAssertTrue(app.buttons["Teljes útvonal"].firstMatch.waitForExistence(timeout: 14))
        shoot("map-back")
    }

    /// Without a network from the start, which then comes back.
    func testPoorNetwork() {
        app.launchEnvironment["NET"] = "off:25"
        app.launch()
        sleep(2)
        shoot("net-home-off")
        tab("Keresés")
        guard tap(app.searchFields.firstMatch) else { return }
        app.searchFields.firstMatch.typeText("Szeged")
        sleep(3)
        shoot("net-search-off")
        // Only the server knows the stops outside Budapest.
        let rural = NSPredicate(format: "label CONTAINS 'Szeged, '")
        XCTAssertEqual(app.buttons.matching(rural).count, 0)
        sleep(22)
        shoot("net-search-back")
        XCTAssert(app.buttons.matching(rural).count > 0, "The search did not repeat itself")
        tab("Kezdőlap")
        sleep(2)
        shoot("net-home-back")
    }

    private func back() {
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        sleep(2)
    }

    /// For a video: every way in and out of a page, over a slow network.
    func testMotionPages() {
        app.launchEnvironment["NET"] = "slow:2"
        app.launchEnvironment["SCREEN"] = "home"
        app.launch()
        sleep(6)
        if tap(row("Blaha Lujza tér M")) {
            sleep(5)
            if tap(row("perc"), wait: 3) {
                sleep(5)
                back()
            }
            back()
        }
        tab("Rutinok")
        sleep(1)
        tab("Úton")
        sleep(1)
        if tap(text("Vonat követése")) {
            sleep(6)
            if tap(row("→", 2)) {
                sleep(4)
                back()
            }
            back()
        }
    }

    /// Page after page inwards and all the way back.
    func testMotionDeep() {
        app.launchEnvironment["NET"] = "slow:1"
        app.launchEnvironment["SCREEN"] = "stop"
        app.launch()
        sleep(7)
        guard tap(row("perc", 1)) else { return }
        sleep(4)
        if tap(app.cells.buttons.matching(NSPredicate(format: "NOT label CONTAINS 'előző'")).element(boundBy: 3)) {
            sleep(4)
            if tap(row("perc", 1)) {
                sleep(4)
                back()
                sleep(1)
            }
            back()
            sleep(1)
        }
        back()
        sleep(1)
        back()
        sleep(1)
        if tap(row("Közeli megállók")) {
            sleep(4)
            if tap(app.cells.buttons.element(boundBy: 0)) {
                sleep(4)
                back()
                sleep(1)
            }
            back()
        }
    }

    /// Everything that comes and goes around a running ride.
    /// The alert at the foot of a ride, which lies outside a list and folds in its own way.
    func testMotionRideAlert() {
        app.launchEnvironment["SCREEN"] = "alerted"
        app.launch()
        sleep(8)
        guard tap(row("Járatinformáció")) else { return }
        sleep(4)
        let follow = app.buttons["Követés indítása"].firstMatch
        guard follow.waitForExistence(timeout: 3), tap(follow) else { return }
        sleep(6)
        // The page below has a row of the same name; only the ride's says whether it is open.
        let alert = app.buttons.matching(identifier: "alerts")
            .matching(NSPredicate(format: "value IN %@", ["Becsukva", "Kinyitva"])).firstMatch
        for _ in 0..<10 where !(alert.exists && alert.isHittable) { app.swipeUp(velocity: .fast) }
        sleep(2)
        shoot("ride-foot")
        guard alert.exists else {
            let all = app.buttons.matching(identifier: "alerts").allElementsBoundByIndex
            return XCTFail("rows: \(all.map { "\($0.frame) \($0.value ?? "-") \($0.isHittable)" })")
        }
        XCTAssertEqual(alert.value as? String, "Becsukva")
        alert.tap()
        sleep(2)
        shoot("ride-alert")
        XCTAssertEqual(alert.value as? String, "Kinyitva")
        alert.tap()
        sleep(2)
        XCTAssertEqual(alert.value as? String, "Becsukva")
    }

    /// Everything that folds open, each opened and closed.
    func testMotionFolds() {
        app.launchEnvironment["SCREEN"] = "stop"
        app.launch()
        sleep(5)
        func fold(_ index: Int) {
            let item = index == 0
                ? app.buttons.matching(NSPredicate(format: "label CONTAINS 'előző megálló'")).firstMatch
                : app.descendants(matching: .any)["alerts"].firstMatch
            guard item.waitForExistence(timeout: 2), item.isHittable else { return }
            item.tap()
            sleep(2)
            shoot("fold\(index)")
            if item.isHittable { item.tap() }
            sleep(2)
        }
        fold(1)
        if tap(row("perc", 0)) {
            sleep(5)
            fold(0)
        }
        app.terminate()
        app.launchEnvironment["SCREEN"] = "alerted"
        app.launch()
        sleep(8)
        fold(1)
        if tap(row("Járatinformáció")) {
            sleep(5)
            fold(1)
            // At night the line may run without a live vehicle.
            let follow = app.buttons["Követés indítása"].firstMatch
            if follow.exists, tap(follow) {
                sleep(5)
                fold(0)
            }
        }
    }

    func testMotionRide() {
        app.launchEnvironment["SCREEN"] = "riding"
        app.launch()
        sleep(9)
        let later = app.buttons.matching(NSPredicate(format: "label CONTAINS 'perc múlva'")).element(boundBy: 1)
        app.swipeUp()
        sleep(1)
        if tap(later) { sleep(3) }
        if tap(app.buttons["Élő megosztás"].firstMatch) {
            sleep(2)
            tap(app.buttons["Bezárás"].firstMatch)
            sleep(2)
        }
        tap(app.buttons["Követés összecsukása"].firstMatch)
        sleep(2)
        tab("Kezdőlap")
        sleep(2)
        tab("Úton")
        sleep(2)
        if tap(app.buttons["Megnyitás"].firstMatch) { sleep(3) }
        tap(app.buttons["Követés befejezése"].firstMatch)
        sleep(1)
        app.buttons.matching(NSPredicate(format: "label == 'Követés befejezése'")).allElementsBoundByIndex.last { $0.isHittable }?.tap()
        sleep(3)
    }

    /// The ways to find a ride, and a ride that ends while its card is on the page.
    func testMotionFind() {
        app.launchEnvironment["SCREEN"] = "mini"
        app.launch()
        sleep(7)
        tab("Úton")
        sleep(1)
        if tap(app.buttons["Befejezés"].firstMatch) { sleep(2) }
        if tap(row("Járatszám megadása")) {
            sleep(2)
            app.typeText("7")
            sleep(1)
            app.typeText("E")
            sleep(3)
            if tap(row("Blaha Lujza")) { sleep(4); back(); sleep(1) }
            closeSearch()
            sleep(1)
            back()
            sleep(1)
        }
        if tap(row("Melyik járat ez?")) {
            sleep(26)
            app.buttons["Bezárás"].firstMatch.tap()
            sleep(1)
        }
    }

    func testMotionSettings() {
        app.launch()
        sleep(3)
        guard tap(app.navigationBars.buttons["Beállítások"].firstMatch) else { return }
        sleep(1)
        for page in ["Statisztikák", "Alkalmazásikon", "Hibajelentés"] where tap(row(page)) {
            sleep(2)
            app.navigationBars[page].buttons.firstMatch.tap()
            sleep(1)
        }
        tap(app.buttons["Kész"].firstMatch)
        sleep(1)
        if tap(row("Útvonaltervezés")), tap(app.searchFields.firstMatch) {
            sleep(1)
            app.typeText("Örs vezér")
            sleep(2)
            if tap(row("Örs vezér")) { sleep(7) }
            if tap(row("Örs vezér")) { sleep(2); tap(app.buttons["Mégsem"].firstMatch); sleep(1) }
            back()
            sleep(1)
        }
    }

    func testMotionSearch() {
        app.launchEnvironment["NET"] = "slow:2"
        app.launch()
        sleep(3)
        tab("Keresés")
        guard tap(app.searchFields.firstMatch) else { return }
        app.searchFields.firstMatch.typeText("7E")
        sleep(4)
        if tap(row("Blaha")) {
            sleep(4)
            back()
        }
        tab("Kezdőlap")
        sleep(1)
        if tap(app.buttons["Beállítások"].firstMatch) {
            sleep(1)
            if tap(row("Statisztikák")) {
                sleep(2)
                app.navigationBars["Statisztikák"].buttons.firstMatch.tap()
                sleep(1)
            }
            app.buttons["Kész"].firstMatch.tap()
            sleep(1)
        }
        if tap(row("Közeli megállók")) {
            sleep(5)
            back()
        }
        if tap(row("Útvonaltervezés")) {
            sleep(2)
            tap(app.buttons["Mégsem"].firstMatch)
            sleep(1)
            back()
        }
    }

    func testLine() {
        app.launch()
        tab("Keresés")
        let field = app.searchFields.firstMatch
        guard tap(field) else { return }
        field.typeText("7E")
        sleep(4)
        shoot("search-line")
        guard tap(row("Blaha")) else { return }
        sleep(4)
        shoot("line")
    }

    func testTrains() {
        app.launch()
        tab("Úton")
        sleep(1)
        shoot("find-ride")
        guard tap(text("Vonat követése")) else { return }
        sleep(12)
        shoot("trains")
        guard tap(row("→", 4)) else { return }
        sleep(6)
        shoot("train")
        app.swipeUp()
        sleep(1)
        shoot("train-stops")
        guard tap(app.buttons["Követés indítása"]) else { return }
        sleep(8)
        shoot("ride-train")
    }

    func testRide() {
        app.launch()
        tab("Úton")
        guard tap(text("Vonat követése")) else { return }
        sleep(8)
        guard tap(row("→", 5)), tap(app.buttons["Követés indítása"]) else { return }
        sleep(3)
        allow()
        sleep(8)
        shoot("ride")
        app.swipeUp()
        sleep(2)
        shoot("ride-open")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shoot("ride-landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        if app.buttons["Követés összecsukása"].exists { app.buttons["Követés összecsukása"].tap() }
        sleep(2)
        shoot("mini-ride")
        // The last row and the button must not end up under the running ride.
        for _ in 0..<4 { app.swipeUp() }
        sleep(1)
        shoot("mini-ride-end")
        XCUIDevice.shared.press(.home)
        sleep(3)
        shoot("island")
    }

    func testRoutine() {
        app.launch()
        tab("Rutinok")
        sleep(1)
        shoot("routines-empty")
        guard tap(app.buttons["Új rutin"].firstMatch), tap(app.buttons["Haza"]) else { return }
        shoot("routine-new")
        guard tap(text("Válassz megállót")), tap(app.searchFields.firstMatch) else { return }
        app.typeText("Blaha Lujza tér M")
        sleep(3)
        shoot("routine-start")
        guard tap(row("Blaha Lujza")), tap(text("Első járat hozzáadása")) else { return }
        sleep(5)
        shoot("routine-lines")
        for line in app.buttons.matching(NSPredicate(format: "label ENDSWITH 'járat'")).allElementsBoundByIndex.prefix(3) { line.tap() }
        sleep(6)
        app.swipeUp()
        sleep(1)
        shoot("routine-alight")
        let stops = app.buttons.matching(NSPredicate(format: "NOT label CONTAINS 'járat' AND NOT label CONTAINS 'Kész' AND NOT label CONTAINS 'Keresés'"))
        stops.element(boundBy: max(0, stops.count - 3)).tap()
        shoot("routine-alight-picked")
        guard tap(app.buttons["Kész"]) else { return }
        sleep(1)
        shoot("routine-edit")
        guard tap(app.buttons["Mentés"]) else { return }
        sleep(4)
        shoot("routines")
        guard tap(row("Haza")) else { return }
        sleep(8)
        shoot("routine-run")
        guard tap(app.buttons["Indítás"]) else { return }
        sleep(3)
        app.tap()
        sleep(6)
        shoot("routine-ride")
    }

    func testSettingsAndPlanner() {
        app.launch()
        guard tap(app.navigationBars.buttons["Beállítások"].firstMatch) else { return }
        sleep(1)
        shoot("settings")
        app.swipeUp()
        sleep(1)
        shoot("settings-end")
        app.swipeDown()
        if tap(text("Alkalmazásikon")) { sleep(1); shoot("icons"); app.navigationBars.buttons.firstMatch.tap() }
        if tap(text("Statisztikák")) { sleep(1); shoot("statistics"); app.navigationBars.buttons.firstMatch.tap() }
        guard tap(app.buttons["Kész"]) else { return }
        // Below the favourites, which may fill the screen.
        for _ in 0..<4 where !text("Útvonaltervezés").isHittable { app.swipeUp(); sleep(1) }
        guard tap(text("Útvonaltervezés")) else { return }
        guard tap(app.searchFields.firstMatch) else { return }
        app.typeText("Örs vezér")
        sleep(3)
        guard tap(row("Örs vezér")) else { return }
        sleep(8)
        shoot("planner")
        if tap(app.disclosureTriangles.firstMatch, wait: 2) || tap(row("átszállás"), wait: 2) { sleep(1); shoot("planner-open"); app.swipeUp(); sleep(1); shoot("planner-end") }
    }

    func testWelcome() {
        // Said outright: a test before this one may have been through the welcome.
        app.launchArguments = ["-onboarding_completed", "<5b66616c73655d>"]
        app.launch()
        sleep(2)
        shoot("welcome")
        for page in 2...5 {
            guard tap(app.buttons["Tovább"]) else { return }
            sleep(1)
            shoot("welcome-\(page)")
        }
        sleep(2)
        shoot("welcome-still")
    }

    /// The icon's menu, then its first button.
    func testIconMenu() {
        app.launch()
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(1)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        springboard.icons["VezBusz"].firstMatch.press(forDuration: 1.3)
        sleep(1)
        shoot("icon-menu")
        guard tap(springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Melyik'")).firstMatch) else { return }
        sleep(4)
        shoot("icon-menu-detect")
        // The same from a cold start.
        app.terminate()
        springboard.icons["VezBusz"].firstMatch.press(forDuration: 1.3)
        guard tap(springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Melyik'")).firstMatch) else { return }
        // On a new phone the welcome comes first, and detection has to follow it.
        if app.buttons["Kihagyás"].waitForExistence(timeout: 3) {
            sleep(2)
            shoot("icon-menu-welcome")
            app.buttons["Kihagyás"].tap()
        }
        XCTAssert(app.navigationBars["Melyik járat ez?"].waitForExistence(timeout: 10), "no detection after a cold start")
        shoot("icon-menu-cold")
    }

    /// Needs somebody to send it notifications meanwhile: `simctl push`, every few seconds.
    func testNotification() {
        app.launchArguments = []
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // Past the welcome and allowed already on a later run.
        if app.buttons["Tovább"].waitForExistence(timeout: 4) {
            for _ in 2...5 { tap(app.buttons["Tovább"]) }
            sleep(1)
            app.buttons.matching(identifier: "Engedélyezés").allElementsBoundByIndex.last?.tap()
            if allowButton.waitForExistence(timeout: 3) { allowButton.tap() }
            tap(app.buttons["Kezdés"])
        }
        for cold in [false, true] {
            if cold { app.terminate() } else { XCUIDevice.shared.press(.home) }
            let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Terelés'")).firstMatch
            guard banner.waitForExistence(timeout: 25) else {
                shoot("no-banner")
                return XCTFail("no banner")
            }
            shoot(cold ? "banner-cold" : "banner")
            banner.tap()
            sleep(5)
            shoot(cold ? "banner-opened-cold" : "banner-opened")
        }
    }

    /// Follows a ride with notifications allowed. Both tests need `simctl push` with the category "approaching" every few seconds.
    private func followWithNotifications() -> XCUIElement {
        let ride = app.buttons["Követés összecsukása"], question = app.alerts["Folytatod a követést?"]
        // Started from a notification the app has no arguments, so the welcome has to be over for good.
        app.launchArguments = []
        app.launch()
        if app.buttons["Kihagyás"].waitForExistence(timeout: 5) { app.buttons["Kihagyás"].tap() }
        sleep(1)
        app.terminate()
        app.launchEnvironment["SCREEN"] = "riding"
        app.launch()
        XCTAssert(ride.waitForExistence(timeout: 40), "no ride")
        sleep(3)
        // Going on with a ride is what makes the app ask whether it may send notifications.
        app.terminate()
        app.launchEnvironment["SCREEN"] = nil
        app.launch()
        XCTAssert(question.waitForExistence(timeout: 15), "not asked")
        question.buttons["Folytatás"].tap()
        allow()
        XCTAssert(ride.waitForExistence(timeout: 40), "not gone on with")
        sleep(3)
        return ride
    }

    private func tapRideBanner(_ name: String) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Mindjárt leszállsz'")).firstMatch
        guard banner.waitForExistence(timeout: 25) else { return XCTFail("no banner") }
        shoot("\(name)-banner")
        banner.tap()
    }

    /// The word about getting off leads back to the ride, from far away and after minutes in the background.
    func testRideFromAfar() {
        let ride = followWithNotifications()
        XCUIDevice.shared.press(.home)
        // The phone is asked where it is only after three minutes.
        sleep(190)
        tapRideBanner("afar")
        XCTAssert(ride.waitForExistence(timeout: 10), "the ride is gone")
        sleep(12)
        shoot("afar")
        XCTAssert(ride.exists, "the ride was dropped")
    }

    /// And when iOS has ended the app meanwhile, without a question.
    func testRideCutOff() {
        let ride = followWithNotifications()
        app.terminate()
        tapRideBanner("cutoff")
        sleep(1)
        shoot("cutoff-loading")
        XCTAssert(ride.waitForExistence(timeout: 40), "not gone on with")
        XCTAssertFalse(app.alerts["Folytatod a követést?"].exists, "asked")
        sleep(4)
        shoot("cutoff")
    }

    /// A ride that was cut off is offered again, and a page that opens with the app is not lost over it.
    func testResume() {
        func open(_ screen: String) {
            app.terminate()
            app.launchEnvironment["SCREEN"] = screen
            app.launch()
        }
        let question = app.alerts["Folytatod a követést?"]
        // Another test may have left something running.
        open("")
        if question.waitForExistence(timeout: 4) { question.buttons["Nem"].tap() }
        open("riding")
        XCTAssert(app.buttons["Követés összecsukása"].waitForExistence(timeout: 40), "no ride")
        sleep(3)

        open("settings")
        XCTAssert(app.navigationBars["Beállítások"].waitForExistence(timeout: 15), "the page was lost")
        XCTAssertFalse(question.exists)
        app.navigationBars["Beállítások"].buttons["Kész"].tap()
        XCTAssert(question.waitForExistence(timeout: 8), "not asked after the page")
        shoot("resume-question")
        question.buttons["Folytatás"].tap()
        // The first time iOS has questions of its own.
        allow()
        XCTAssert(app.buttons["Követés összecsukása"].waitForExistence(timeout: 40), "not gone on with")
        sleep(4)
        shoot("resumed")

        open("")
        XCTAssert(question.waitForExistence(timeout: 15), "not asked")
        question.buttons["Nem"].tap()
        sleep(2)
        open("")
        XCTAssertFalse(question.waitForExistence(timeout: 6), "asked again")
        app.launchEnvironment["SCREEN"] = nil
    }

    /// The link leads nowhere, so this ends at the page that says so.
    func testPastedLink() {
        UIPasteboard.general.string = "Itt vagyok: https://vezbusz.xtn.hu/s/AbCdEf123456"
        app.launch()
        tab("Úton")
        sleep(2)
        shoot("paste")
        let button = app.buttons.matching(NSPredicate(format: "label IN {'Paste', 'Beillesztés'}")).firstMatch
        guard tap(button) else { return }
        sleep(4)
        shoot("pasted")
    }

    /// Lock screen card and expanded island of a followed train.
    func testLiveActivity() {
        app.launchEnvironment["SCREEN"] = "riding"
        app.launch()
        sleep(12)
        app.tap()
        sleep(2)
        shoot("riding")
        XCUIDevice.shared.press(.home)
        sleep(2)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).press(forDuration: 1.5)
        sleep(2)
        shoot("island-open")
        XCUIDevice.shared.press(.home)
        sleep(1)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.01))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.9)))
        sleep(2)
        shoot("lock-screen")
    }

    func testDarkTrains() { testTrains() }

    func testDarkPlanner() { testSettingsAndPlanner() }

    func testDarkHome() { testSearchStopAndTrip() }

    /// Adds the departures widget from the gallery; the simulator speaks English.
    func testWidget() {
        app.launch()
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(1)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).press(forDuration: 2)
        sleep(1)
        shoot("home-screen-edit")
        guard tap(springboard.buttons["Edit"].firstMatch) else { return }
        sleep(1)
        shoot("home-screen-menu")
        guard tap(springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'widget'")).firstMatch) else { return }
        sleep(2)
        guard tap(springboard.searchFields.firstMatch) else { return }
        springboard.typeText("VezBusz")
        sleep(3)
        shoot("widget-gallery")
        guard tap(springboard.cells.matching(NSPredicate(format: "label CONTAINS 'VezBusz'")).firstMatch) else { return }
        sleep(4)
        shoot("widget-small")
        springboard.swipeLeft()
        sleep(3)
        shoot("widget-medium")
        guard tap(springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch) else { return }
        sleep(8)
        shoot("widget-placed")
    }

    // MARK: - Test round

    private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    /// Taps when there is something to tap, and leaves a picture and the tree behind when not.
    @discardableResult
    private func tapIf(_ element: XCUIElement, _ tag: String, wait: Double = 5, in root: XCUIApplication? = nil) -> Bool {
        if element.waitForExistence(timeout: wait) {
            element.tap()
            return true
        }
        shoot("qa-nincs-\(tag)")
        if let folder = ProcessInfo.processInfo.environment["SHOTS"] {
            try? (root ?? app).debugDescription.write(toFile: "\(folder)/qa-nincs-\(tag).txt", atomically: true, encoding: .utf8)
        }
        return false
    }

    private func any(_ words: String, in root: XCUIApplication) -> XCUIElement {
        root.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", words)).firstMatch
    }

    private func point(_ x: Double, _ y: Double) -> XCUICoordinate {
        springboard.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    func testQAFavorites() {
        app.launch()
        sleep(6)
        shoot("qa-fav-home")
        let favorite = row("Blaha Lujza")
        guard favorite.waitForExistence(timeout: 5) else { return shoot("qa-fav-none") }
        favorite.press(forDuration: 1.5)
        sleep(2)
        shoot("qa-fav-menu")
        if tapIf(app.buttons["Átnevezés"].firstMatch, "rename") {
            sleep(2)
            shoot("qa-fav-rename-empty")
            app.typeText("Munkahely melletti nagyon hosszú nevű megálló")
            shoot("qa-fav-rename-typed")
            tapIf(app.buttons["Mentés"].firstMatch, "save")
            sleep(4)
            shoot("qa-fav-renamed")
        }
        row("Munkahely").swipeLeft()
        sleep(1)
        shoot("qa-fav-swipe")
        app.swipeDown()
        sleep(1)
        if tapIf(app.navigationBars.buttons["Sorrend"].firstMatch, "order") {
            sleep(1)
            shoot("qa-fav-reorder")
            let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
            if handles.count > 1 {
                handles.element(boundBy: 0).press(forDuration: 0.6, thenDragTo: handles.element(boundBy: handles.count - 1))
                sleep(1)
                shoot("qa-fav-reorder-moved")
            }
            tapIf(app.navigationBars.buttons["Kész"].firstMatch, "done")
            sleep(4)
            shoot("qa-fav-reordered")
        }
        row("Blaha").press(forDuration: 1.5)
        if tapIf(app.buttons["Eltávolítás"].firstMatch, "remove") {
            sleep(3)
            shoot("qa-fav-removed")
        }
    }

    func testQARoutineManage() {
        app.launch()
        sleep(3)
        if app.buttons["Követés összecsukása"].exists { app.buttons["Követés összecsukása"].tap() }
        tab("Rutinok")
        sleep(6)
        shoot("qa-routines")
        let home = row("Haza")
        guard home.waitForExistence(timeout: 5) else { return shoot("qa-routine-none") }
        home.press(forDuration: 1.5)
        sleep(2)
        shoot("qa-routine-menu")
        if tapIf(app.buttons["Szerkesztés"].firstMatch, "edit") {
            sleep(2)
            shoot("qa-routine-editor")
            app.swipeUp()
            sleep(1)
            shoot("qa-routine-editor-end")
            tapIf(app.buttons["Mégsem"].firstMatch, "cancel")
            sleep(1)
            shoot("qa-routine-editor-closed")
        }
        if tapIf(row("Haza"), "open") {
            sleep(8)
            shoot("qa-routine-run")
            if tapIf(app.buttons["Terv kitűzése"].firstMatch, "pin") {
                sleep(3)
                shoot("qa-routine-pinned")
            }
            tab("Kezdőlap")
            sleep(4)
            shoot("qa-home-pinned")
            tab("Rutinok")
            sleep(2)
            if app.navigationBars.buttons["Rutinok"].exists { app.navigationBars.buttons["Rutinok"].tap() }
            sleep(2)
            shoot("qa-routines-pinned")
        }
        row("Haza").swipeLeft()
        sleep(1)
        shoot("qa-routine-swipe")
        if tapIf(app.buttons["Törlés"].firstMatch, "delete") {
            sleep(2)
            shoot("qa-routine-deleted")
        }
        if tapIf(app.buttons["Visszavonás"].firstMatch, "undo") {
            sleep(2)
            shoot("qa-routine-undone")
        }
    }

    func testQADetect() {
        app.launch()
        sleep(3)
        tab("Úton")
        sleep(2)
        shoot("qa-uton")
        if app.buttons["Befejezés"].exists {
            app.buttons["Befejezés"].tap()
            sleep(3)
            shoot("qa-uton-after-stop")
        }
        if tapIf(row("Melyik járat"), "detect") {
            sleep(1)
            shoot("qa-detect-1")
            sleep(4)
            allow()
            sleep(4)
            shoot("qa-detect-2")
            sleep(20)
            shoot("qa-detect-3")
            allow()
            if app.buttons["Bezárás"].exists { app.buttons["Bezárás"].firstMatch.tap() }
        }
        sleep(2)
        if app.buttons["Követés összecsukása"].exists { app.buttons["Követés összecsukása"].tap() }
        tab("Úton")
        if tapIf(row("Járatszám megadása"), "number") {
            sleep(2)
            shoot("qa-number-empty")
            let field = app.searchFields.firstMatch
            if tapIf(field, "number-field") {
                field.typeText("9")
                sleep(3)
                shoot("qa-number-9")
                field.typeText("07")
                sleep(3)
                shoot("qa-number-907")
                if tapIf(row("907"), "route") {
                    sleep(6)
                    shoot("qa-number-vehicles")
                }
            }
        }
    }

    func testQASettings() {
        app.launch()
        guard tapIf(app.navigationBars.buttons["Beállítások"].firstMatch, "settings") else { return }
        sleep(1)
        if tapIf(text("Statisztikák"), "stats") {
            sleep(2)
            shoot("qa-stats")
            app.swipeUp()
            sleep(1)
            shoot("qa-stats-end")
            app.navigationBars.buttons.firstMatch.tap()
            sleep(1)
        }
        if tapIf(text("Téma"), "theme") {
            sleep(1)
            shoot("qa-theme-menu")
            tapIf(app.buttons["Sötét"].firstMatch, "dark")
            sleep(2)
            shoot("qa-theme-dark")
            tapIf(text("Téma"), "theme-again")
            tapIf(app.buttons["Rendszer"].firstMatch, "system")
            sleep(2)
            shoot("qa-theme-back")
        }
        app.swipeUp()
        sleep(1)
        if tapIf(text("Hibajelentés"), "bug") {
            sleep(2)
            shoot("qa-bug")
            app.swipeUp()
            sleep(1)
            shoot("qa-bug-end")
            app.navigationBars.buttons.firstMatch.tap()
            sleep(1)
        }
        if tapIf(text("Adatvédelmi"), "privacy") {
            sleep(5)
            shoot("qa-privacy")
        }
    }

    func testQARide() {
        app.launchEnvironment["SCREEN"] = "riding"
        app.launch()
        sleep(12)
        allow()
        sleep(2)
        shoot("qa-ride")
        if tapIf(app.buttons["Élő megosztás"].firstMatch, "share") {
            sleep(2)
            shoot("qa-share")
            app.swipeUp()
            sleep(1)
            shoot("qa-share-up")
            tapIf(app.buttons["Bezárás"].firstMatch, "share-close")
            sleep(2)
        }
        app.swipeUp()
        sleep(2)
        shoot("qa-ride-open")
        let later = app.buttons.matching(NSPredicate(format: "label CONTAINS 'perc múlva'")).element(boundBy: 1)
        if tapIf(later, "destination") {
            sleep(3)
            shoot("qa-ride-destination")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shoot("qa-ride-landscape")
        app.swipeUp()
        sleep(2)
        shoot("qa-ride-landscape-scrolled")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        if tapIf(app.buttons["Követés összecsukása"].firstMatch, "collapse") {
            sleep(2)
            shoot("qa-mini")
            tab("Kezdőlap")
            sleep(3)
            shoot("qa-mini-home")
        }
    }

    /// Turning the phone on the ride page, also while the map is not where it usually is. For looking at: record the screen.
    func testMapTurn() {
        app.launchEnvironment["SCREEN"] = "riding"
        app.launch()
        guard app.buttons["Követés összecsukása"].waitForExistence(timeout: 30) else { return XCTFail("no ride") }
        sleep(6)
        func turn(_ name: String, _ way: UIDeviceOrientation, _ rest: UInt32 = 3) {
            print("MARK \(name) \(Date().timeIntervalSince1970)")
            XCUIDevice.shared.orientation = way
            sleep(rest)
            shoot("turn-\(name)")
            // MapKit makes its own name grow on a map that lies askew.
            let label = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Jogi'")).firstMatch
            if label.exists { XCTAssertLessThan(min(label.frame.height, label.frame.width), 45, "\(name): \(label.frame)") }
        }
        turn("follow", .landscapeLeft)
        turn("follow-back", .portrait)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.2)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)))
        sleep(1)
        XCTAssert(app.buttons["Jármű követése"].exists, "looks around")
        // That is the moment to come back to the vehicle, without waiting any longer.
        turn("moved", .landscapeRight)
        XCTAssert(app.buttons["Teljes útvonal"].exists, "follows again")
        turn("moved-back", .portrait)
        app.buttons["Teljes útvonal"].tap()
        sleep(3)
        turn("overview", .landscapeLeft)
        turn("overview-back", .portrait)
        // Of the whole trip the rider looks at a part, and wants to see just that from the side too.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.2)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.3)))
        sleep(1)
        turn("part", .landscapeLeft)
        turn("part-back", .portrait)
        app.buttons["Jármű követése"].tap()
        sleep(3)
        // Turned back before the map has come round.
        print("MARK quick \(Date().timeIntervalSince1970)")
        XCUIDevice.shared.orientation = .landscapeLeft
        usleep(700_000)
        turn("quick-back", .portrait)
        // Turned right over before that.
        print("MARK over \(Date().timeIntervalSince1970)")
        XCUIDevice.shared.orientation = .landscapeLeft
        usleep(900_000)
        turn("over-now", .landscapeRight, 4)
        turn("over-back", .portrait)
        app.swipeUp()
        sleep(2)
        turn("high", .landscapeLeft)
        turn("high-back", .portrait)
    }

    func testQALandscape() {
        for screen in ["home", "stop", "trip", "line", "train", "planner", "settings", "routines", "find", "trains"] {
            app.launchEnvironment["SCREEN"] = screen
            app.launch()
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(8)
            shoot("qa-land-\(screen)")
        }
        XCUIDevice.shared.orientation = .portrait
    }

    func testQALandscapeButtons() {
        XCUIDevice.shared.orientation = .landscapeLeft
        for screen in ["trip", "train", "ruraltrip"] {
            app.launchEnvironment["SCREEN"] = screen
            app.launch()
            sleep(8)
            shoot("qa-button-\(screen)")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shoot("qa-button-portrait")
    }

    func testQAScroll() {
        for screen in ["stop", "trip", "line", "train"] {
            app.launchEnvironment["SCREEN"] = screen
            app.launch()
            sleep(9)
            app.swipeUp()
            app.swipeUp()
            app.swipeUp(velocity: .fast)
            app.swipeUp(velocity: .fast)
            sleep(2)
            shoot("qa-end-\(screen)")
        }
    }

    func testQALinks() {
        app.launch()
        sleep(4)
        for (tag, link) in [("viewer", "veszbusz://s/AAAAAAAAAAAA"), ("group", "veszbusz://g/AAAAAAAAAAAA"),
                            ("invite", "veszbusz://join/AAAAAAAAAAAA?key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&from=Teszt&route=7E")] {
            XCUIDevice.shared.system.open(URL(string: link)!)
            if springboard.buttons["Open"].waitForExistence(timeout: 2) { springboard.buttons["Open"].tap() }
            sleep(7)
            shoot("qa-link-\(tag)")
            app.launch()
            sleep(2)
        }
    }

    /// The island before and after iOS has asked whether Live Activities may stay.
    func testIsland() {
        app.launchEnvironment["SCREEN"] = "riding"
        app.launch()
        let next = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Következő megálló'")).firstMatch
        XCTAssert(next.waitForExistence(timeout: 60), "No ride was started")
        shoot("island-0-app")
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(3)
        shoot("island-1")
        point(0.5, 0.03).press(forDuration: 1.5)
        sleep(1)
        shoot("island-2-open")
        XCUIDevice.shared.press(.home)
        sleep(1)
        point(0.2, 0.01).press(forDuration: 0.1, thenDragTo: point(0.2, 0.9))
        sleep(2)
        shoot("island-3-lock")
        if allowButton.waitForExistence(timeout: 2) { allowButton.tap() }
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(3)
        shoot("island-4")
        sleep(12)
        shoot("island-5")
    }

    func testQALiveActivity() {
        app.launchEnvironment["SCREEN"] = "riding"
        app.launch()
        sleep(12)
        app.tap()
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(3)
        shoot("qa-island-compact")
        point(0.35, 0.025).press(forDuration: 1.5)
        sleep(1)
        shoot("qa-island-press-left")
        XCUIDevice.shared.press(.home)
        sleep(2)
        point(0.68, 0.025).press(forDuration: 1.5)
        sleep(1)
        shoot("qa-island-press-right")
        XCUIDevice.shared.press(.home)
        sleep(2)
        point(0.2, 0.01).press(forDuration: 0.1, thenDragTo: point(0.2, 0.9))
        sleep(2)
        shoot("qa-lock")
        if allowButton.waitForExistence(timeout: 2) {
            allowButton.tap()
            sleep(2)
            shoot("qa-lock-allowed")
        }
        if tapIf(any("Leállítás", in: springboard), "stop", in: springboard) {
            sleep(6)
            shoot("qa-lock-after-stop")
        }
        app.launchEnvironment = [:]
        app.activate()
        sleep(3)
        shoot("qa-app-after-stop")
    }

    func testQAWidget() {
        app.launch()
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(1)
        point(0.5, 0.72).press(forDuration: 2)
        sleep(1)
        guard tapIf(springboard.buttons["Edit"].firstMatch, "w-edit", in: springboard) else { return }
        sleep(2)
        shoot("qa-widget-edit-menu")
        // Querying the menu closes it on a loaded simulator; "Add Widget" is its first row.
        point(0.37, 0.107).tap()
        sleep(3)
        shoot("qa-widget-gallery")
        let search = springboard.searchFields.firstMatch
        if tapIf(search, "w-search", in: springboard) {
            springboard.typeText("VezBusz")
            sleep(3)
            shoot("qa-widget-search")
        }
        let cell = springboard.cells.matching(NSPredicate(format: "label CONTAINS 'VezBusz'")).firstMatch
        let found = cell.waitForExistence(timeout: 4) ? cell : springboard.staticTexts["VezBusz"].firstMatch
        guard tapIf(found, "w-app", in: springboard) else { return }
        sleep(5)
        shoot("qa-widget-small")
        springboard.swipeLeft()
        sleep(3)
        shoot("qa-widget-medium")
        springboard.swipeLeft()
        sleep(3)
        shoot("qa-widget-large")
        springboard.swipeLeft()
        sleep(3)
        shoot("qa-widget-favorites-medium")
        springboard.swipeLeft()
        sleep(3)
        shoot("qa-widget-favorites-large")
        guard tapIf(springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch, "w-place", in: springboard) else { return }
        sleep(10)
        shoot("qa-widget-placed")
    }

    /// Long press on the placed widget, then its settings.
    /// Since iOS 18 a long press on the icon can turn it into the app's widget.
    func testWidgetFromIcon() {
        app.launchEnvironment["SCREEN"] = "home"
        app.launch()
        sleep(5)
        XCUIDevice.shared.press(.home)
        sleep(2)
        var icon = springboard.icons["VezBusz"].firstMatch
        for _ in 0..<3 where !icon.isHittable {
            springboard.swipeLeft()
            sleep(1)
            icon = springboard.icons["VezBusz"].firstMatch
        }
        icon.press(forDuration: 1.6)
        sleep(2)
        shoot("wi-menu")
        let labels = springboard.buttons.allElementsBoundByIndex.prefix(40).map { "\($0.label)|\($0.identifier)" }
        print("WIDGETBUTTONS", labels)
        let sizes = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'widget' OR identifier CONTAINS[c] 'widget' OR label IN {'Small','Medium','Large'}"))
        print("WIDGETSIZES", sizes.count)
        guard sizes.count > 0 else { return }
        sizes.element(boundBy: min(1, sizes.count - 1)).tap()
        sleep(8)
        shoot("wi-placed")
    }

    func testQAWidgetEdit() {
        XCUIDevice.shared.press(.home)
        sleep(2)
        shoot("qa-widget-home")
        let widget = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Blaha' OR label CONTAINS 'Indulások'")).firstMatch
        guard widget.waitForExistence(timeout: 5) else { _ = tapIf(widget, "w-placed", wait: 1, in: springboard); return }
        widget.press(forDuration: 1.5)
        sleep(2)
        shoot("qa-widget-menu")
        guard tapIf(any("Edit Widget", in: springboard), "w-editmenu", in: springboard) else { return }
        sleep(3)
        shoot("qa-widget-config")
        if tapIf(any("Choose", in: springboard), "w-choose", in: springboard) {
            sleep(4)
            shoot("qa-widget-choose")
            let search = springboard.searchFields.firstMatch
            if search.waitForExistence(timeout: 3) {
                search.tap()
                springboard.typeText("Deak")
                sleep(5)
                shoot("qa-widget-choose-search")
                if tapIf(any("Deák Ferenc tér", in: springboard), "w-pick", in: springboard) {
                    sleep(4)
                    shoot("qa-widget-picked")
                    point(0.5, 0.92).tap()
                    sleep(8)
                    shoot("qa-widget-after-edit")
                }
            }
        }
    }

    func testQAControls() {
        app.launch()
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(1)
        point(0.92, 0.005).press(forDuration: 0.1, thenDragTo: point(0.92, 0.6))
        sleep(2)
        shoot("qa-cc")
        point(0.5, 0.93).press(forDuration: 2)
        sleep(2)
        shoot("qa-cc-edit")
        guard tapIf(any("Add a Control", in: springboard), "cc-add", in: springboard) else { return }
        sleep(3)
        shoot("qa-cc-gallery")
        let search = springboard.searchFields.firstMatch
        if tapIf(search, "cc-search", in: springboard) {
            springboard.typeText("VezBusz")
            sleep(3)
            shoot("qa-cc-search")
        }
    }

    func testQAWelcome() {
        app.launchArguments = ["-onboarding_completed", "<5b66616c73655d>"]
        app.launch()
        sleep(3)
        shoot("qa-welcome-1")
        for page in 2...5 {
            guard tapIf(app.buttons["Tovább"].firstMatch, "next-\(page)") else { return }
            sleep(2)
            shoot("qa-welcome-\(page)")
        }
        // From here on the app knows it by itself, however it is started.
        tapIf(app.buttons["Kezdés"].firstMatch, "welcome-done")
        sleep(2)
    }

    func testIcons() {
        app.launch()
        guard tap(app.navigationBars.buttons["Beállítások"].firstMatch), tap(text("Alkalmazásikon")) else { return }
        sleep(1)
        shoot("icons")
        guard tap(app.buttons["Lila"]) else { return }
        sleep(3)
        shoot("icons-picked")
        app.launchArguments = []
        app.launch()
        sleep(2)
        shoot("welcome")
    }
}
