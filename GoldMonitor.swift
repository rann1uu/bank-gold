import AppKit
import Foundation
import ServiceManagement
@preconcurrency import UserNotifications

private struct GoldProduct {
    enum ID: String {
        case zheshang
        case icbc
    }

    let id: ID
    let name: String
    let statusName: String
    let marketClosureNote: String
    let productSKU: String
    let productPage: URL

    var menuTitle: String {
        "\(name)（\(marketClosureNote)）"
    }

    static let all: [GoldProduct] = [
        GoldProduct(
            id: .zheshang,
            name: "浙商银行财富金",
            statusName: "浙",
            marketClosureNote: "常规休市：周六 02:30 至周一 09:00",
            productSKU: "1961543816",
            productPage: URL(string: "https://m.jdjygold.com/finance-gold/gold-standard/home/?productSku=1961543816")!
        ),
        GoldProduct(
            id: .icbc,
            name: "工银积存金",
            statusName: "工",
            marketClosureNote: "常规休市：22:30 至次日 09:10，周末连续休市",
            productSKU: "2005453243",
            productPage: URL(string: "https://m.jdjygold.com/fg/icbc/home/")!
        )
    ]

    static func product(for id: ID) -> GoldProduct? {
        all.first { $0.id == id }
    }
}

private enum AppConfig {
    static let endpoint = URL(string: "https://api.jdjygold.com/gw2/generic/hj/h5/m/cfGetLatestPriceInfo")!
    static let refreshInterval: TimeInterval = 5
    static let staleAfter: TimeInterval = 180
}

private struct Quote: Equatable {
    let buyPrice: Double
    let sellPrice: Double
    let yesterdayPrice: Double
    let changeAmount: Double
    let changeRate: Double
    let sourceTime: Date
    let isMarketClosed: Bool

    var isStale: Bool {
        Date().timeIntervalSince(sourceTime) > AppConfig.staleAfter
    }
}

private struct StatusBarDisplay: Equatable {
    let text: String
    let marketClosed: Bool
    let toolTip: String

    static func make(
        product: GoldProduct,
        quote: Quote?,
        failureCount: Int,
        hidePrice: Bool
    ) -> StatusBarDisplay {
        guard let quote else {
            let text = hidePrice ? product.statusName : "\(product.statusName) --.--"
            return StatusBarDisplay(text: text, marketClosed: false, toolTip: product.name)
        }

        let marketState = quote.isMarketClosed ? " · 休市中" : ""
        if hidePrice {
            return StatusBarDisplay(
                text: product.statusName,
                marketClosed: false,
                toolTip: "\(product.name)\(marketState)"
            )
        }

        let hasWarning = !quote.isMarketClosed && (quote.isStale || failureCount > 0)
        let warning = hasWarning ? " ⚠︎" : ""
        let title = String(format: "%@ %.2f%@", product.statusName, quote.buyPrice, warning)
        let toolTip = String(
            format: "%@ %.2f 元/克%@",
            product.name,
            quote.buyPrice,
            marketState
        )
        return StatusBarDisplay(text: title, marketClosed: quote.isMarketClosed, toolTip: toolTip)
    }
}

private struct QuoteEnvelope: Decodable {
    let success: Bool
    let resultData: ResultData

    struct ResultData: Decodable {
        let code: String
        let data: Datas?
        let message: String?
    }

    struct Datas: Decodable {
        let buyPrice: String?
        let sellPrice: String?
        let price: String
        let yesterdayPrice: String
        let upAndDownAmt: String
        let upAndDownRate: String
        let time: String
        let productSku: String
        let demode: Bool?
    }
}

private enum QuoteError: LocalizedError {
    case badResponse
    case service(String)
    case invalidData
    case productMismatch
    case timeout

    var errorDescription: String? {
        switch self {
        case .badResponse:
            return "行情服务响应异常"
        case .service(let message):
            return message
        case .invalidData:
            return "行情数据格式异常"
        case .productMismatch:
            return "行情产品校验失败"
        case .timeout:
            return "行情请求超时"
        }
    }
}

private final class QuoteService {
    static func makeRequest(for product: GoldProduct) -> URLRequest {
        var request = URLRequest(url: AppConfig.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://www.jd.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.jd.com/", forHTTPHeaderField: "Referer")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "reqData": ["productSku": product.productSKU]
        ])
        return request
    }

    @discardableResult
    func fetch(product: GoldProduct, completion: @escaping (Result<Quote, Error>) -> Void) -> URLSessionDataTask {
        let task = URLSession.shared.dataTask(with: Self.makeRequest(for: product)) { data, response, error in
            let result = Self.makeResult(
                data: data,
                response: response,
                error: error,
                expectedSKU: product.productSKU
            )
            DispatchQueue.main.async {
                completion(result)
            }
        }
        task.resume()
        return task
    }

    static func makeResult(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        expectedSKU: String
    ) -> Result<Quote, Error> {
        if let error {
            return .failure(error)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            return .failure(QuoteError.badResponse)
        }
        guard let data else {
            return .failure(QuoteError.badResponse)
        }
        return decode(data: data, expectedSKU: expectedSKU)
    }

    static func decode(data: Data, expectedSKU: String) -> Result<Quote, Error> {
        do {
            let envelope = try JSONDecoder().decode(QuoteEnvelope.self, from: data)
            guard envelope.success,
                  envelope.resultData.code == "00000000",
                  let item = envelope.resultData.data else {
                return .failure(QuoteError.service(envelope.resultData.message ?? "行情服务暂时不可用"))
            }
            guard item.productSku == expectedSKU else {
                return .failure(QuoteError.productMismatch)
            }

            let rateText = item.upAndDownRate
                .replacingOccurrences(of: "%", with: "")
                .replacingOccurrences(of: "+", with: "")
            let buyText = item.buyPrice ?? item.price
            let sellText = item.sellPrice ?? item.price
            guard let buyPrice = Double(buyText),
                  let sellPrice = Double(sellText),
                  let yesterday = Double(item.yesterdayPrice),
                  let amount = Double(item.upAndDownAmt.replacingOccurrences(of: "+", with: "")),
                  let rate = Double(rateText),
                  let milliseconds = Double(item.time),
                  buyPrice > 0,
                  sellPrice > 0,
                  milliseconds > 0 else {
                return .failure(QuoteError.invalidData)
            }

            return .success(Quote(
                buyPrice: buyPrice,
                sellPrice: sellPrice,
                yesterdayPrice: yesterday,
                changeAmount: amount,
                changeRate: rate,
                sourceTime: Date(timeIntervalSince1970: milliseconds / 1_000),
                isMarketClosed: item.demode ?? false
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
    private let buyItem = NSMenuItem(title: "买入价格  --.-- 元/克", action: nil, keyEquivalent: "")
    private let sellItem = NSMenuItem(title: "赎回价格  --.-- 元/克", action: nil, keyEquivalent: "")
    private let changeItem = NSMenuItem(title: "当日涨跌  --", action: nil, keyEquivalent: "")
    private let timeItem = NSMenuItem(title: "银行时间  --:--:--", action: nil, keyEquivalent: "")
    private let stateItem = NSMenuItem(title: "正在获取行情…", action: nil, keyEquivalent: "")
    private let lowerAlertItem = NSMenuItem(title: "跌到提醒  未设置", action: #selector(setLowerAlert), keyEquivalent: "")
    private let upperAlertItem = NSMenuItem(title: "涨到提醒  未设置", action: #selector(setUpperAlert), keyEquivalent: "")
    private let hidePriceItem = NSMenuItem(title: "隐藏状态栏金价", action: #selector(toggleHideStatusBarPrice), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "登录时启动", action: #selector(toggleLoginItem), keyEquivalent: "")

    private var bankItems: [GoldProduct.ID: NSMenuItem] = [:]
    private var refreshTimer: Timer?
    private var lastQuotes: [GoldProduct.ID: Quote] = [:]
    private var activeRequest: URLSessionDataTask?
    private var activeRequestID: UUID?
    private var activeRequestProductID: GoldProduct.ID?
    private var failureCounts: [GoldProduct.ID: Int] = [:]
    private var lowerTriggered: Set<GoldProduct.ID> = []
    private var upperTriggered: Set<GoldProduct.ID> = []

    private var selectedProductID: GoldProduct.ID = .zheshang
    private var isStatusBarPriceHidden = false

    private static let hideStatusBarPriceKey = "hideStatusBarPrice"

    private var selectedProduct: GoldProduct {
        GoldProduct.product(for: selectedProductID) ?? GoldProduct.all[0]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        selectedProductID = initialProductID()
        isStatusBarPriceHidden = initialHideStatusBarPrice()
        configureStatusItem()
        configureMenu()
        showSelectedProduct()
        updateLoginItemState()
        if CommandLine.arguments.contains("--ui-test-switch-to-icbc") {
            selectProduct(.icbc, persist: false)
        } else {
            refreshQuote()
        }
        refreshTimer = Timer.scheduledTimer(
            timeInterval: AppConfig.refreshInterval,
            target: self,
            selector: #selector(refreshQuote),
            userInfo: nil,
            repeats: true
        )
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--ui-test-") }) {
            perform(#selector(openMenuForUITest), with: nil, afterDelay: 2)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        cancelActiveRequest()
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.title = "Au --.--"
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        button.toolTip = "银行积存金价"
        statusItem.menu = menu
    }

    private func configureMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        let bankTitleItem = NSMenuItem(title: "监测银行", action: nil, keyEquivalent: "")
        bankTitleItem.isEnabled = false
        bankTitleItem.attributedTitle = NSAttributedString(
            string: "监测银行",
            attributes: [.font: NSFont.boldSystemFont(ofSize: 13)]
        )
        menu.addItem(bankTitleItem)

        for product in GoldProduct.all {
            let item = NSMenuItem(title: product.menuTitle, action: #selector(selectBank(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = product.id.rawValue
            bankItems[product.id] = item
            menu.addItem(item)
        }

        menu.addItem(.separator())
        [buyItem, sellItem, changeItem, timeItem, stateItem].forEach {
            $0.isEnabled = false
            menu.addItem($0)
        }

        menu.addItem(.separator())
        lowerAlertItem.target = self
        upperAlertItem.target = self
        menu.addItem(lowerAlertItem)
        menu.addItem(upperAlertItem)

        let clearAlertsItem = NSMenuItem(title: "清除当前价格提醒", action: #selector(clearCurrentAlerts), keyEquivalent: "")
        clearAlertsItem.target = self
        menu.addItem(clearAlertsItem)

        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(refreshQuote), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)
        menu.addItem(.separator())

        hidePriceItem.target = self
        menu.addItem(hidePriceItem)

        loginItem.target = self
        menu.addItem(loginItem)

        let sourceItem = NSMenuItem(title: "打开当前产品页面", action: #selector(openProductPage), keyEquivalent: "")
        sourceItem.target = self
        menu.addItem(sourceItem)

        let noteItem = NSMenuItem(title: "每 5 秒刷新当前银行 · 交易费用以实际页面为准", action: nil, keyEquivalent: "")
        noteItem.isEnabled = false
        menu.addItem(noteItem)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出银行金价", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func menuWillOpen(_ menu: NSMenu) {
        showSelectedProduct()
        updateLoginItemState()
    }

    @objc private func selectBank(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let id = GoldProduct.ID(rawValue: rawValue) else {
            return
        }
        selectProduct(id, persist: true)
    }

    private func selectProduct(_ id: GoldProduct.ID, persist: Bool) {
        guard id != selectedProductID else { return }
        cancelActiveRequest()
        selectedProductID = id
        if persist {
            UserDefaults.standard.set(id.rawValue, forKey: "selectedProductID")
        }
        showSelectedProduct()
        refreshQuote()
    }

    private func initialProductID() -> GoldProduct.ID {
        if CommandLine.arguments.contains("--ui-test-zheshang") ||
            CommandLine.arguments.contains("--ui-test-switch-to-icbc") {
            return .zheshang
        }
        if CommandLine.arguments.contains("--ui-test-icbc") {
            return .icbc
        }
        guard let stored = UserDefaults.standard.string(forKey: "selectedProductID"),
              let id = GoldProduct.ID(rawValue: stored) else {
            return .zheshang
        }
        return id
    }

    private func initialHideStatusBarPrice() -> Bool {
        if CommandLine.arguments.contains("--ui-test-hide-price") {
            return true
        }
        return UserDefaults.standard.bool(forKey: Self.hideStatusBarPriceKey)
    }

    @objc private func toggleHideStatusBarPrice() {
        isStatusBarPriceHidden.toggle()
        UserDefaults.standard.set(isStatusBarPriceHidden, forKey: Self.hideStatusBarPriceKey)
        updateHidePriceItemState()
        renderStatusBar()
    }

    private func updateHidePriceItemState() {
        hidePriceItem.state = isStatusBarPriceHidden ? .on : .off
    }

    @objc private func openMenuForUITest() {
        guard let button = statusItem.button else { return }
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 2),
            in: button
        )
    }

    private func showSelectedProduct() {
        let product = selectedProduct
        for (id, item) in bankItems {
            item.state = id == product.id ? .on : .off
        }
        updateAlertMenuTitles(for: product)
        updateHidePriceItemState()

        if let quote = lastQuotes[product.id] {
            render(product: product, quote: quote)
        } else {
            buyItem.title = "买入价格  --.-- 元/克"
            sellItem.title = "赎回价格  --.-- 元/克"
            changeItem.title = "当日涨跌  --"
            timeItem.title = "银行时间  --:--:--"
            stateItem.title = "正在获取行情…"
        }
        renderStatusBar()
    }

    @objc private func refreshQuote() {
        let product = selectedProduct
        guard activeRequestProductID != product.id else { return }
        if lastQuotes[product.id] == nil {
            stateItem.title = "正在获取行情…"
        }

        let requestID = UUID()
        activeRequestID = requestID
        activeRequestProductID = product.id
        activeRequest = service.fetch(product: product) { [weak self] result in
            guard let self else { return }
            guard self.activeRequestID == requestID else { return }
            self.activeRequest = nil
            self.activeRequestID = nil
            self.activeRequestProductID = nil
            switch result {
            case .success(let quote):
                self.failureCounts[product.id] = 0
                self.lastQuotes[product.id] = quote
                guard self.selectedProductID == product.id else { return }
                self.render(product: product, quote: quote)
                self.checkAlerts(product: product, quote: quote)
            case .failure(let error):
                self.failureCounts[product.id, default: 0] += 1
                guard self.selectedProductID == product.id else { return }
                self.renderFailure(product: product, error: error)
            }
            self.renderStatusBar()
        }
    }

    private func cancelActiveRequest() {
        activeRequestID = nil
        activeRequestProductID = nil
        activeRequest?.cancel()
        activeRequest = nil
    }

    private func render(product: GoldProduct, quote: Quote) {
        buyItem.title = String(format: "买入价格  %.2f 元/克", quote.buyPrice)
        sellItem.title = String(format: "赎回价格  %.2f 元/克", quote.sellPrice)

        let sign = quote.changeAmount > 0 ? "+" : ""
        changeItem.title = String(
            format: "当日涨跌  %@%.2f（%@%.2f%%）",
            sign,
            quote.changeAmount,
            sign,
            quote.changeRate
        )
        timeItem.title = "银行时间  \(Self.timeFormatter.string(from: quote.sourceTime))"
        if quote.isMarketClosed {
            stateItem.title = "休市中，显示最近价格"
        } else {
            stateItem.title = quote.isStale ? "行情暂未更新，显示最近价格" : "行情正常"
        }
    }

    private func renderFailure(product: GoldProduct, error: Error) {
        if lastQuotes[product.id] != nil {
            stateItem.title = "刷新失败，显示最近价格（第 \(failureCounts[product.id, default: 1]) 次）"
        } else {
            buyItem.title = "买入价格  暂无数据"
            sellItem.title = "赎回价格  暂无数据"
            stateItem.title = error.localizedDescription
        }
    }

    private func renderStatusBar() {
        let product = selectedProduct
        let display = StatusBarDisplay.make(
            product: product,
            quote: lastQuotes[product.id],
            failureCount: failureCounts[product.id, default: 0],
            hidePrice: isStatusBarPriceHidden
        )
        setStatusBarTitle(display.text, marketClosed: display.marketClosed)
        statusItem.button?.toolTip = display.toolTip
    }

    private func setStatusBarTitle(_ text: String, marketClosed: Bool) {
        guard let button = statusItem.button else { return }

        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let title = NSMutableAttributedString(string: text, attributes: [.font: font])
        if marketClosed,
           let symbol = NSImage(
               systemSymbolName: "pause.circle.fill",
               accessibilityDescription: "休市中"
           )?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) {
            symbol.isTemplate = true
            let attachment = NSTextAttachment()
            attachment.image = symbol
            attachment.bounds = NSRect(x: 0, y: -1, width: 12, height: 12)
            title.append(NSAttributedString(string: " "))
            title.append(NSAttributedString(attachment: attachment))
        }

        button.attributedTitle = title
        button.setAccessibilityLabel(marketClosed ? "\(text)，休市中" : text)
    }

    private func threshold(for product: GoldProduct, kind: String) -> Double? {
        let key = thresholdKey(for: product, kind: kind)
        if let number = UserDefaults.standard.object(forKey: key) as? NSNumber {
            return number.doubleValue > 0 ? number.doubleValue : nil
        }

        if product.id == .zheshang,
           let oldNumber = UserDefaults.standard.object(forKey: kind) as? NSNumber,
           oldNumber.doubleValue > 0 {
            return oldNumber.doubleValue
        }
        return nil
    }

    private func setThreshold(_ value: Double?, for product: GoldProduct, kind: String) {
        let key = thresholdKey(for: product, kind: kind)
        if let value {
            UserDefaults.standard.set(value, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        if kind == "lowerThreshold" {
            lowerTriggered.remove(product.id)
        } else {
            upperTriggered.remove(product.id)
        }
        updateAlertMenuTitles(for: product)
    }

    private func thresholdKey(for product: GoldProduct, kind: String) -> String {
        "\(kind).\(product.id.rawValue)"
    }

    private func checkAlerts(product: GoldProduct, quote: Quote) {
        if let lower = threshold(for: product, kind: "lowerThreshold") {
            if quote.buyPrice <= lower, !lowerTriggered.contains(product.id) {
                lowerTriggered.insert(product.id)
                sendNotification(
                    title: "\(product.name)跌到提醒",
                    body: String(format: "当前买入价 %.2f 元/克，已到达 %.2f", quote.buyPrice, lower)
                )
            } else if quote.buyPrice > lower {
                lowerTriggered.remove(product.id)
            }
        }

        if let upper = threshold(for: product, kind: "upperThreshold") {
            if quote.buyPrice >= upper, !upperTriggered.contains(product.id) {
                upperTriggered.insert(product.id)
                sendNotification(
                    title: "\(product.name)涨到提醒",
                    body: String(format: "当前买入价 %.2f 元/克，已到达 %.2f", quote.buyPrice, upper)
                )
            } else if quote.buyPrice < upper {
                upperTriggered.remove(product.id)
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
        let product = selectedProduct
        presentThresholdDialog(
            title: "设置\(product.name)跌到提醒",
            current: threshold(for: product, kind: "lowerThreshold")
        ) { [weak self] value in
            self?.setThreshold(value, for: product, kind: "lowerThreshold")
            if let quote = self?.lastQuotes[product.id] {
                self?.checkAlerts(product: product, quote: quote)
            }
        }
    }

    @objc private func setUpperAlert() {
        let product = selectedProduct
        presentThresholdDialog(
            title: "设置\(product.name)涨到提醒",
            current: threshold(for: product, kind: "upperThreshold")
        ) { [weak self] value in
            self?.setThreshold(value, for: product, kind: "upperThreshold")
            if let quote = self?.lastQuotes[product.id] {
                self?.checkAlerts(product: product, quote: quote)
            }
        }
    }

    private func presentThresholdDialog(
        title: String,
        current: Double?,
        completion: (Double?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "提醒按买入价格判断。输入每克价格，留空可取消这一项提醒。"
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

    @objc private func clearCurrentAlerts() {
        let product = selectedProduct
        setThreshold(nil, for: product, kind: "lowerThreshold")
        setThreshold(nil, for: product, kind: "upperThreshold")
    }

    private func updateAlertMenuTitles(for product: GoldProduct) {
        if let value = threshold(for: product, kind: "lowerThreshold") {
            lowerAlertItem.title = String(format: "跌到提醒  %.2f 元/克", value)
        } else {
            lowerAlertItem.title = "跌到提醒  未设置"
        }
        if let value = threshold(for: product, kind: "upperThreshold") {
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
        NSWorkspace.shared.open(selectedProduct.productPage)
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

private final class ProbeResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: Result<Quote, Error>?

    func store(_ result: Result<Quote, Error>) {
        lock.lock()
        storedResult = result
        lock.unlock()
    }

    func result() -> Result<Quote, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return storedResult
    }
}

private enum CommandLineMode {
    static func runSelfTest() -> Int32 {
        let fixture = """
        {"resultData":{"code":"00000000","data":{"buyPrice":"812.34","sellPrice":"811.20","upAndDownRate":"+1.25%","productSku":"2005453243","price":"812.34","yesterdayPrice":"802.31","upAndDownAmt":"+10.03","time":"1785912716000","demode":false},"message":"成功"},"success":true}
        """
        guard case .success(let quote) = QuoteService.decode(
            data: Data(fixture.utf8),
            expectedSKU: "2005453243"
        ) else {
            fputs("self-test: decode failed\n", stderr)
            return 1
        }
        guard quote.buyPrice == 812.34,
              quote.sellPrice == 811.20,
              quote.yesterdayPrice == 802.31,
              quote.changeAmount == 10.03,
              quote.changeRate == 1.25,
              !quote.isMarketClosed else {
            fputs("self-test: values failed\n", stderr)
            return 1
        }
        let closedFixture = fixture.replacingOccurrences(of: "\"demode\":false", with: "\"demode\":true")
        guard case .success(let closedQuote) = QuoteService.decode(
            data: Data(closedFixture.utf8),
            expectedSKU: "2005453243"
        ), closedQuote.isMarketClosed else {
            fputs("self-test: market state failed\n", stderr)
            return 1
        }
        let staleQuote = Quote(
            buyPrice: quote.buyPrice,
            sellPrice: quote.sellPrice,
            yesterdayPrice: quote.yesterdayPrice,
            changeAmount: quote.changeAmount,
            changeRate: quote.changeRate,
            sourceTime: Date(timeIntervalSinceNow: -(AppConfig.staleAfter + 1)),
            isMarketClosed: false
        )
        guard staleQuote.isStale else {
            fputs("self-test: stale detection failed\n", stderr)
            return 1
        }
        guard case .failure = QuoteService.decode(data: Data("{}".utf8), expectedSKU: "2005453243") else {
            fputs("self-test: invalid response handling failed\n", stderr)
            return 1
        }
        guard case .failure = QuoteService.decode(data: Data(fixture.utf8), expectedSKU: "1961543816") else {
            fputs("self-test: product validation failed\n", stderr)
            return 1
        }
        guard AppConfig.refreshInterval == 5, GoldProduct.all.count == 2 else {
            fputs("self-test: product configuration failed\n", stderr)
            return 1
        }
        let zheshang = GoldProduct.all[0]
        let icbc = GoldProduct.all[1]
        let freshQuote = Quote(
            buyPrice: quote.buyPrice,
            sellPrice: quote.sellPrice,
            yesterdayPrice: quote.yesterdayPrice,
            changeAmount: quote.changeAmount,
            changeRate: quote.changeRate,
            sourceTime: Date(),
            isMarketClosed: false
        )
        guard StatusBarDisplay.make(product: zheshang, quote: nil, failureCount: 0, hidePrice: false) ==
                StatusBarDisplay(text: "浙 --.--", marketClosed: false, toolTip: zheshang.name),
              StatusBarDisplay.make(product: zheshang, quote: nil, failureCount: 0, hidePrice: true) ==
                StatusBarDisplay(text: "浙", marketClosed: false, toolTip: zheshang.name),
              StatusBarDisplay.make(product: icbc, quote: freshQuote, failureCount: 0, hidePrice: false) ==
                StatusBarDisplay(text: "工 812.34", marketClosed: false, toolTip: "工银积存金 812.34 元/克"),
              StatusBarDisplay.make(product: icbc, quote: staleQuote, failureCount: 0, hidePrice: false) ==
                StatusBarDisplay(text: "工 812.34 ⚠︎", marketClosed: false, toolTip: "工银积存金 812.34 元/克"),
              StatusBarDisplay.make(product: icbc, quote: closedQuote, failureCount: 0, hidePrice: false) ==
                StatusBarDisplay(text: "工 812.34", marketClosed: true, toolTip: "工银积存金 812.34 元/克 · 休市中"),
              StatusBarDisplay.make(product: icbc, quote: freshQuote, failureCount: 0, hidePrice: true) ==
                StatusBarDisplay(text: "工", marketClosed: false, toolTip: "工银积存金"),
              StatusBarDisplay.make(product: icbc, quote: staleQuote, failureCount: 1, hidePrice: true) ==
                StatusBarDisplay(text: "工", marketClosed: false, toolTip: "工银积存金"),
              StatusBarDisplay.make(product: icbc, quote: closedQuote, failureCount: 0, hidePrice: true) ==
                StatusBarDisplay(text: "工", marketClosed: false, toolTip: "工银积存金 · 休市中") else {
            fputs("self-test: status bar display failed\n", stderr)
            return 1
        }
        print("self-test: passed")
        return 0
    }

    static func runProbe() -> Int32 {
        var quoteOutputs: [[String: Any]] = []

        for product in GoldProduct.all {
            switch fetchQuote(for: product) {
            case .success(let quote):
                quoteOutputs.append([
                    "product": product.name,
                    "productSku": product.productSKU,
                    "buyPrice": quote.buyPrice,
                    "sellPrice": quote.sellPrice,
                    "changeAmount": quote.changeAmount,
                    "changeRate": quote.changeRate,
                    "sourceTime": ISO8601DateFormatter().string(from: quote.sourceTime),
                    "marketClosed": quote.isMarketClosed,
                    "stale": quote.isStale
                ])
            case .failure(let error):
                fputs("probe failed for \(product.name): \(error.localizedDescription)\n", stderr)
                return 1
            }
        }

        let output: [String: Any] = [
            "refreshIntervalSeconds": AppConfig.refreshInterval,
            "quotes": quoteOutputs
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            fputs("probe failed: output encoding failed\n", stderr)
            return 1
        }
        print(text)
        return 0
    }

    private static func fetchQuote(for product: GoldProduct) -> Result<Quote, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        let resultBox = ProbeResultBox()

        URLSession.shared.dataTask(with: QuoteService.makeRequest(for: product)) { data, response, error in
            let result = QuoteService.makeResult(
                data: data,
                response: response,
                error: error,
                expectedSKU: product.productSKU
            )
            resultBox.store(result)
            semaphore.signal()
        }.resume()

        guard semaphore.wait(timeout: .now() + 15) == .success else {
            return .failure(QuoteError.timeout)
        }
        return resultBox.result() ?? .failure(QuoteError.badResponse)
    }
}

@main
private struct BankGoldMain {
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
