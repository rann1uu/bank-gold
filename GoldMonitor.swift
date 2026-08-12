import AppKit
import Foundation
import ServiceManagement
@preconcurrency import UserNotifications

private enum AppConfig {
    static let productName = "浙商银行财富金"
    static let productSKU = "1961543816"
    static let endpoint = URL(string: "https://api.jdjygold.com/gw2/generic/jrm/h5/m/stdLatestPrice?productSku=1961543816")!
    static let productPage = URL(string: "https://m.jdjygold.com/finance-gold/gold-standard/home/?productSku=1961543816")!
    static let refreshInterval: TimeInterval = 5
    static let staleAfter: TimeInterval = 180
}

private struct Quote: Equatable {
    let price: Double
    let yesterdayPrice: Double
    let changeAmount: Double
    let changeRate: Double
    let sourceTime: Date

    var isStale: Bool {
        Date().timeIntervalSince(sourceTime) > AppConfig.staleAfter
    }
}

private struct QuoteEnvelope: Decodable {
    let success: Bool
    let resultData: ResultData

    struct ResultData: Decodable {
        let datas: Datas?
        let status: String
    }

    struct Datas: Decodable {
        let price: String
        let yesterdayPrice: String
        let upAndDownAmt: String
        let upAndDownRate: String
        let time: String
    }
}

private enum QuoteError: LocalizedError {
    case badResponse
    case service(String)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .badResponse:
            return "行情服务响应异常"
        case .service(let message):
            return message
        case .invalidData:
            return "行情数据格式异常"
        }
    }
}

private final class QuoteService {
    static func makeRequest() -> URLRequest {
        var request = URLRequest(url: AppConfig.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://www.jd.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.jd.com/", forHTTPHeaderField: "Referer")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "reqData": ["productSku": AppConfig.productSKU]
        ])
        return request
    }

    func fetch(completion: @escaping (Result<Quote, Error>) -> Void) {
        URLSession.shared.dataTask(with: Self.makeRequest()) { data, response, error in
            let result: Result<Quote, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                result = .failure(QuoteError.badResponse)
            } else if let data {
                result = Self.decode(data: data)
            } else {
                result = .failure(QuoteError.badResponse)
            }

            DispatchQueue.main.async {
                completion(result)
            }
        }.resume()
    }

    static func decode(data: Data) -> Result<Quote, Error> {
        do {
            let envelope = try JSONDecoder().decode(QuoteEnvelope.self, from: data)
            guard envelope.success, envelope.resultData.status == "SUCCESS", let item = envelope.resultData.datas else {
                return .failure(QuoteError.service("行情服务暂时不可用"))
            }

            let rateText = item.upAndDownRate
                .replacingOccurrences(of: "%", with: "")
                .replacingOccurrences(of: "+", with: "")
            guard let price = Double(item.price),
                  let yesterday = Double(item.yesterdayPrice),
                  let amount = Double(item.upAndDownAmt.replacingOccurrences(of: "+", with: "")),
                  let rate = Double(rateText),
                  let milliseconds = Double(item.time),
                  price > 0,
                  milliseconds > 0 else {
                return .failure(QuoteError.invalidData)
            }

            return .success(Quote(
                price: price,
                yesterdayPrice: yesterday,
                changeAmount: amount,
                changeRate: rate,
                sourceTime: Date(timeIntervalSince1970: milliseconds / 1_000)
            ))
        } catch {
            return .failure(error)
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let service = QuoteService()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()

    private let priceItem = NSMenuItem(title: "积存金价  --.-- 元/克", action: nil, keyEquivalent: "")
    private let changeItem = NSMenuItem(title: "当日涨跌  --", action: nil, keyEquivalent: "")
    private let timeItem = NSMenuItem(title: "银行时间  --:--:--", action: nil, keyEquivalent: "")
    private let stateItem = NSMenuItem(title: "正在获取行情…", action: nil, keyEquivalent: "")
    private let lowerAlertItem = NSMenuItem(title: "跌到提醒  未设置", action: #selector(setLowerAlert), keyEquivalent: "")
    private let upperAlertItem = NSMenuItem(title: "涨到提醒  未设置", action: #selector(setUpperAlert), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "登录时启动", action: #selector(toggleLoginItem), keyEquivalent: "")

    private var refreshTimer: Timer?
    private var lastQuote: Quote?
    private var lowerTriggered = false
    private var upperTriggered = false
    private var requestInFlight = false
    private var failureCount = 0

    private var lowerThreshold: Double? {
        get {
            let value = UserDefaults.standard.double(forKey: "lowerThreshold")
            return value > 0 ? value : nil
        }
        set {
            UserDefaults.standard.set(newValue ?? 0, forKey: "lowerThreshold")
            lowerTriggered = false
            updateAlertMenuTitles()
        }
    }

    private var upperThreshold: Double? {
        get {
            let value = UserDefaults.standard.double(forKey: "upperThreshold")
            return value > 0 ? value : nil
        }
        set {
            UserDefaults.standard.set(newValue ?? 0, forKey: "upperThreshold")
            upperTriggered = false
            updateAlertMenuTitles()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureStatusItem()
        configureMenu()
        updateAlertMenuTitles()
        updateLoginItemState()
        refreshQuote()
        refreshTimer = Timer.scheduledTimer(
            timeInterval: AppConfig.refreshInterval,
            target: self,
            selector: #selector(refreshQuote),
            userInfo: nil,
            repeats: true
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.title = "Au --.--"
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        button.toolTip = AppConfig.productName
        statusItem.menu = menu
    }

    private func configureMenu() {
        menu.delegate = self
        menu.autoenablesItems = false
        priceItem.isEnabled = false
        changeItem.isEnabled = false
        timeItem.isEnabled = false
        stateItem.isEnabled = false

        let titleItem = NSMenuItem(title: AppConfig.productName, action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        titleItem.attributedTitle = NSAttributedString(
            string: AppConfig.productName,
            attributes: [.font: NSFont.boldSystemFont(ofSize: 13)]
        )
        menu.addItem(titleItem)
        menu.addItem(priceItem)
        menu.addItem(changeItem)
        menu.addItem(timeItem)
        menu.addItem(stateItem)
        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(refreshQuote), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        lowerAlertItem.target = self
        upperAlertItem.target = self
        menu.addItem(lowerAlertItem)
        menu.addItem(upperAlertItem)

        let clearAlertsItem = NSMenuItem(title: "清除价格提醒", action: #selector(clearAlerts), keyEquivalent: "")
        clearAlertsItem.target = self
        menu.addItem(clearAlertsItem)
        menu.addItem(.separator())

        loginItem.target = self
        menu.addItem(loginItem)

        let sourceItem = NSMenuItem(title: "打开产品页面", action: #selector(openProductPage), keyEquivalent: "")
        sourceItem.target = self
        menu.addItem(sourceItem)

        let noteItem = NSMenuItem(title: "每 5 秒刷新 · 交易费用以实际页面为准", action: nil, keyEquivalent: "")
        noteItem.isEnabled = false
        menu.addItem(noteItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出浙商金价", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateLoginItemState()
        if let quote = lastQuote {
            render(quote)
        }
    }

    @objc private func refreshQuote() {
        guard !requestInFlight else { return }
        requestInFlight = true
        if lastQuote == nil {
            stateItem.title = "正在获取行情…"
        }

        service.fetch { [weak self] result in
            guard let self else { return }
            self.requestInFlight = false
            switch result {
            case .success(let quote):
                self.failureCount = 0
                self.lastQuote = quote
                self.render(quote)
                self.checkAlerts(quote)
            case .failure(let error):
                self.failureCount += 1
                self.renderFailure(error)
            }
        }
    }

    private func render(_ quote: Quote) {
        statusItem.button?.title = String(format: "Au %.2f", quote.price)
        priceItem.title = String(format: "积存金价  %.2f 元/克", quote.price)

        let sign = quote.changeAmount > 0 ? "+" : ""
        changeItem.title = String(
            format: "当日涨跌  %@%.2f（%@%.2f%%）",
            sign,
            quote.changeAmount,
            sign,
            quote.changeRate
        )
        timeItem.title = "银行时间  \(Self.timeFormatter.string(from: quote.sourceTime))"

        if quote.isStale {
            stateItem.title = "行情暂未更新，显示最近价格"
            statusItem.button?.title = String(format: "Au %.2f ⚠︎", quote.price)
        } else {
            stateItem.title = "行情正常"
        }
        statusItem.button?.toolTip = String(format: "%@ %.2f 元/克", AppConfig.productName, quote.price)
    }

    private func renderFailure(_ error: Error) {
        if let quote = lastQuote {
            statusItem.button?.title = String(format: "Au %.2f ⚠︎", quote.price)
            stateItem.title = "刷新失败，显示最近价格（第 \(failureCount) 次）"
        } else {
            statusItem.button?.title = "Au 获取失败"
            priceItem.title = "积存金价  暂无数据"
            stateItem.title = error.localizedDescription
        }
    }

    private func checkAlerts(_ quote: Quote) {
        if let lower = lowerThreshold {
            if quote.price <= lower, !lowerTriggered {
                lowerTriggered = true
                sendNotification(title: "浙商金价跌到提醒", body: String(format: "当前 %.2f 元/克，已到达 %.2f", quote.price, lower))
            } else if quote.price > lower {
                lowerTriggered = false
            }
        }

        if let upper = upperThreshold {
            if quote.price >= upper, !upperTriggered {
                upperTriggered = true
                sendNotification(title: "浙商金价涨到提醒", body: String(format: "当前 %.2f 元/克，已到达 %.2f", quote.price, upper))
            } else if quote.price < upper {
                upperTriggered = false
            }
        }
    }

    private func sendNotification(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(request)
        }
    }

    @objc private func setLowerAlert() {
        presentThresholdDialog(title: "设置跌到提醒", current: lowerThreshold) { [weak self] value in
            self?.lowerThreshold = value
            if let quote = self?.lastQuote {
                self?.checkAlerts(quote)
            }
        }
    }

    @objc private func setUpperAlert() {
        presentThresholdDialog(title: "设置涨到提醒", current: upperThreshold) { [weak self] value in
            self?.upperThreshold = value
            if let quote = self?.lastQuote {
                self?.checkAlerts(quote)
            }
        }
    }

    private func presentThresholdDialog(title: String, current: Double?, completion: (Double?) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "输入每克价格。留空可取消这一项提醒。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = "例如 900.00"
        if let current {
            field.stringValue = String(format: "%.2f", current)
        }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        if text.isEmpty {
            completion(nil)
        } else if let value = Double(text), value > 0 {
            completion(value)
        } else {
            showMessage(title: "价格格式有误", detail: "请输入大于 0 的数字。")
        }
    }

    @objc private func clearAlerts() {
        lowerThreshold = nil
        upperThreshold = nil
    }

    private func updateAlertMenuTitles() {
        if let value = lowerThreshold {
            lowerAlertItem.title = String(format: "跌到提醒  %.2f 元/克", value)
        } else {
            lowerAlertItem.title = "跌到提醒  未设置"
        }
        if let value = upperThreshold {
            upperAlertItem.title = String(format: "涨到提醒  %.2f 元/克", value)
        } else {
            upperAlertItem.title = "涨到提醒  未设置"
        }
    }

    @objc private func toggleLoginItem() {
        guard #available(macOS 13.0, *) else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            updateLoginItemState()
        } catch {
            showMessage(title: "设置失败", detail: "请把应用放入“应用程序”文件夹后再试。")
        }
    }

    private func updateLoginItemState() {
        guard #available(macOS 13.0, *) else {
            loginItem.isEnabled = false
            return
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func openProductPage() {
        NSWorkspace.shared.open(AppConfig.productPage)
    }

    private func showMessage(title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "知道了")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()
}

private enum CommandLineMode {
    static func runSelfTest() -> Int32 {
        let fixture = """
        {"resultData":{"datas":{"upAndDownRate":"+1.25%","productSku":"1961543816","price":"812.34","yesterdayPrice":"802.31","upAndDownAmt":"+10.03","time":"1785912716000"},"status":"SUCCESS"},"success":true}
        """
        guard case .success(let quote) = QuoteService.decode(data: Data(fixture.utf8)) else {
            fputs("self-test: decode failed\n", stderr)
            return 1
        }
        guard quote.price == 812.34,
              quote.yesterdayPrice == 802.31,
              quote.changeAmount == 10.03,
              quote.changeRate == 1.25 else {
            fputs("self-test: values failed\n", stderr)
            return 1
        }
        let staleQuote = Quote(
            price: quote.price,
            yesterdayPrice: quote.yesterdayPrice,
            changeAmount: quote.changeAmount,
            changeRate: quote.changeRate,
            sourceTime: Date(timeIntervalSinceNow: -(AppConfig.staleAfter + 1))
        )
        guard staleQuote.isStale else {
            fputs("self-test: stale detection failed\n", stderr)
            return 1
        }
        guard case .failure = QuoteService.decode(data: Data("{}".utf8)) else {
            fputs("self-test: invalid response handling failed\n", stderr)
            return 1
        }
        guard AppConfig.refreshInterval == 5 else {
            fputs("self-test: refresh interval failed\n", stderr)
            return 1
        }
        print("self-test: passed")
        return 0
    }

    static func runProbe() -> Int32 {
        let semaphore = DispatchSemaphore(value: 0)
        var exitCode: Int32 = 1
        URLSession.shared.dataTask(with: QuoteService.makeRequest()) { data, response, error in
            let result: Result<Quote, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                result = .failure(QuoteError.badResponse)
            } else if let data {
                result = QuoteService.decode(data: data)
            } else {
                result = .failure(QuoteError.badResponse)
            }
            switch result {
            case .success(let quote):
                let output: [String: Any] = [
                    "product": AppConfig.productName,
                    "price": quote.price,
                    "changeAmount": quote.changeAmount,
                    "changeRate": quote.changeRate,
                    "sourceTime": ISO8601DateFormatter().string(from: quote.sourceTime),
                    "stale": quote.isStale
                ]
                if let data = try? JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys]),
                   let text = String(data: data, encoding: .utf8) {
                    print(text)
                    exitCode = 0
                }
            case .failure(let error):
                fputs("probe failed: \(error.localizedDescription)\n", stderr)
            }
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 15)
        return exitCode
    }
}

@main
private struct ZheshangGoldMain {
    static func main() {
        if CommandLine.arguments.contains("--self-test") {
            exit(CommandLineMode.runSelfTest())
        }
        if CommandLine.arguments.contains("--probe") {
            exit(CommandLineMode.runProbe())
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
