import AppKit
import Foundation
import ServiceManagement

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
    static let intradayTrendEndpoint = URL(string: "https://api.jdjygold.com/gw2/generic/hj/h5/m/cfGetPriceTrendChart")!
    static let klineTrendEndpoint = URL(string: "https://api.jdjygold.com/gw2/generic/hj/h5/m/cfGetQuotesPriceKLine")!
    static let refreshInterval: TimeInterval = 5
    static let staleAfter: TimeInterval = 180
    static let intradayCacheTTL: TimeInterval = 60
    static let historyCacheTTL: TimeInterval = 300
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

private enum PriceTrendPeriod: String, CaseIterable {
    case today
    case month1
    case month3
    case month6
    case year1

    var title: String {
        switch self {
        case .today: return "今日"
        case .month1: return "近1月"
        case .month3: return "近3月"
        case .month6: return "近6月"
        case .year1: return "近1年"
        }
    }

    var apiPeriodType: String? {
        switch self {
        case .today: return nil
        case .month1: return "m1"
        case .month3: return "m3"
        case .month6: return "m6"
        case .year1: return "y1"
        }
    }

    var cacheTTL: TimeInterval {
        self == .today ? AppConfig.intradayCacheTTL : AppConfig.historyCacheTTL
    }
}

private struct TrendCacheKey: Hashable {
    let productID: GoldProduct.ID
    let period: PriceTrendPeriod
}

private struct PricePoint: Equatable {
    let axisLabel: String
    let detailLabel: String
    let price: Double
}

private struct PriceTrendSeries: Equatable {
    let period: PriceTrendPeriod
    let points: [PricePoint]
    let changeRate: Double
    let minPrice: Double
    let maxPrice: Double
    let fetchedAt: Date
}

private enum PriceTrendState: Equatable {
    case loading
    case loaded(PriceTrendSeries)
    case failed(String)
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

private struct IntradayTrendEnvelope: Decodable {
    let success: Bool
    let resultData: ResultData

    struct ResultData: Decodable {
        let code: String
        let data: Datas?
        let message: String?
    }

    struct Datas: Decodable {
        let dataList: [Item]?
    }

    struct Item: Decodable {
        let goldPriceTime: String
        let goldPrice: String
    }
}

private struct KLineTrendEnvelope: Decodable {
    let success: Bool
    let resultData: ResultData

    struct ResultData: Decodable {
        let code: String
        let data: Datas?
        let message: String?
    }

    struct Datas: Decodable {
        let raisePercent: String?
        let line: [Item]?
    }

    struct Item: Decodable {
        let date: String
        let price: String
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

private final class PriceTrendService {
    static func makeRequest(for product: GoldProduct, period: PriceTrendPeriod) -> URLRequest {
        let url: URL
        let reqData: [String: String]
        if let periodType = period.apiPeriodType {
            url = AppConfig.klineTrendEndpoint
            reqData = [
                "productSku": product.productSKU,
                "periodType": periodType
            ]
        } else {
            url = AppConfig.intradayTrendEndpoint
            reqData = [
                "appChannel": "11",
                "beginTime": "",
                "priceType": "buy",
                "productSku": product.productSKU
            ]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://www.jd.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.jd.com/", forHTTPHeaderField: "Referer")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["reqData": reqData])
        return request
    }

    @discardableResult
    func fetch(
        product: GoldProduct,
        period: PriceTrendPeriod,
        completion: @escaping (Result<PriceTrendSeries, Error>) -> Void
    ) -> URLSessionDataTask {
        let task = URLSession.shared.dataTask(with: Self.makeRequest(for: product, period: period)) { data, response, error in
            let result = Self.makeResult(data: data, response: response, error: error, period: period)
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
        period: PriceTrendPeriod,
        now: Date = Date()
    ) -> Result<PriceTrendSeries, Error> {
        if let error {
            return .failure(error)
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            return .failure(QuoteError.badResponse)
        }
        guard let data else {
            return .failure(QuoteError.badResponse)
        }
        return decode(data: data, period: period, now: now)
    }

    static func decode(
        data: Data,
        period: PriceTrendPeriod,
        now: Date = Date()
    ) -> Result<PriceTrendSeries, Error> {
        if period == .today {
            return decodeIntraday(data: data, now: now)
        }
        return decodeKLine(data: data, period: period, now: now)
    }

    private static func decodeIntraday(data: Data, now: Date) -> Result<PriceTrendSeries, Error> {
        do {
            let envelope = try JSONDecoder().decode(IntradayTrendEnvelope.self, from: data)
            guard envelope.success,
                  envelope.resultData.code == "00000000",
                  let list = envelope.resultData.data?.dataList else {
                return .failure(QuoteError.service(envelope.resultData.message ?? "走势服务暂时不可用"))
            }

            let points: [PricePoint] = list.compactMap { item in
                guard let price = Double(item.goldPrice), price > 0 else { return nil }
                let (axisLabel, detailLabel) = formatIntradayTime(item.goldPriceTime)
                return PricePoint(axisLabel: axisLabel, detailLabel: detailLabel, price: price)
            }
            return buildSeries(period: .today, points: points, reportedRatio: nil, now: now)
        } catch {
            return .failure(error)
        }
    }

    private static func decodeKLine(
        data: Data,
        period: PriceTrendPeriod,
        now: Date
    ) -> Result<PriceTrendSeries, Error> {
        do {
            let envelope = try JSONDecoder().decode(KLineTrendEnvelope.self, from: data)
            guard envelope.success,
                  envelope.resultData.code == "00000000",
                  let payload = envelope.resultData.data,
                  let line = payload.line else {
                return .failure(QuoteError.service(envelope.resultData.message ?? "走势服务暂时不可用"))
            }

            let points: [PricePoint] = line.compactMap { item in
                guard let price = Double(item.price), price > 0 else { return nil }
                let (axisLabel, detailLabel) = formatKLineDate(item.date, period: period)
                return PricePoint(axisLabel: axisLabel, detailLabel: detailLabel, price: price)
            }
            let reportedRatio = payload.raisePercent.flatMap { Double($0.replacingOccurrences(of: "+", with: "")) }
            return buildSeries(period: period, points: points, reportedRatio: reportedRatio, now: now)
        } catch {
            return .failure(error)
        }
    }

    private static func buildSeries(
        period: PriceTrendPeriod,
        points: [PricePoint],
        reportedRatio: Double?,
        now: Date
    ) -> Result<PriceTrendSeries, Error> {
        guard let first = points.first,
              let last = points.last,
              let minPrice = points.map(\.price).min(),
              let maxPrice = points.map(\.price).max() else {
            return .failure(QuoteError.invalidData)
        }

        let changeRate: Double
        if let reportedRatio {
            changeRate = reportedRatio * 100
        } else if first.price > 0 {
            changeRate = ((last.price - first.price) / first.price) * 100
        } else {
            changeRate = 0
        }

        return .success(PriceTrendSeries(
            period: period,
            points: points,
            changeRate: changeRate,
            minPrice: minPrice,
            maxPrice: maxPrice,
            fetchedAt: now
        ))
    }

    private static func formatIntradayTime(_ raw: String) -> (axis: String, detail: String) {
        let parts = raw.split(separator: " ")
        guard parts.count == 2 else {
            return (raw, raw)
        }
        let datePart = parts[0]
        let timePart = parts[1]
        let hm = String(timePart.prefix(5))
        let md = datePart.count >= 10 ? String(datePart.suffix(5)) : String(datePart)
        return (hm, "\(md) \(hm)")
    }

    private static func formatKLineDate(_ raw: String, period: PriceTrendPeriod) -> (axis: String, detail: String) {
        guard raw.count == 8 else {
            return (raw, raw)
        }
        let yStart = raw.startIndex
        let mStart = raw.index(yStart, offsetBy: 4)
        let dStart = raw.index(yStart, offsetBy: 6)
        let year = raw[yStart..<mStart]
        let month = raw[mStart..<dStart]
        let day = raw[dStart..<raw.endIndex]
        let detail = "\(year)-\(month)-\(day)"
        let axis = period == .year1 ? "\(year.suffix(2))-\(month)" : "\(month)-\(day)"
        return (axis, detail)
    }
}

@MainActor
private final class PriceTrendCanvasView: NSView {
    var onHoverPoint: ((PricePoint?) -> Void)?

    private var state: PriceTrendState = .loading
    private var hoveredIndex: Int?
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    func update(state: PriceTrendState) {
        self.state = state
        hoveredIndex = nil
        onHoverPoint?(nil)
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        updateHover(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard hoveredIndex != nil else { return }
        hoveredIndex = nil
        onHoverPoint?(nil)
        needsDisplay = true
    }

    private func updateHover(with event: NSEvent) {
        guard case .loaded(let series) = state, !series.points.isEmpty else { return }
        let location = convert(event.locationInWindow, from: nil)
        let plotRect = plotBounds()
        guard plotRect.width > 0 else { return }

        let index: Int
        if series.points.count == 1 {
            index = 0
        } else {
            let clampedX = min(max(location.x, plotRect.minX), plotRect.maxX)
            let progress = (clampedX - plotRect.minX) / plotRect.width
            let rawIndex = Int((progress * CGFloat(series.points.count - 1)).rounded())
            index = min(max(rawIndex, 0), series.points.count - 1)
        }

        if hoveredIndex != index {
            hoveredIndex = index
            onHoverPoint?(series.points[index])
            needsDisplay = true
        }
    }

    private func plotBounds() -> NSRect {
        bounds.insetBy(dx: 10, dy: 12)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let cardPath = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.labelColor.withAlphaComponent(0.035).setFill()
        cardPath.fill()
        NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
        cardPath.lineWidth = 0.75
        cardPath.stroke()

        switch state {
        case .loading:
            drawCenteredText("正在加载历史走势…", color: .secondaryLabelColor)
        case .failed(let message):
            drawCenteredText(message, color: .secondaryLabelColor)
        case .loaded(let series):
            drawSeries(series)
        }
    }

    private func drawCenteredText(_ text: String, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5),
            .foregroundColor: color
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let point = NSPoint(
            x: (bounds.width - size.width) / 2,
            y: (bounds.height - size.height) / 2
        )
        (text as NSString).draw(at: point, withAttributes: attributes)
    }

    private func drawSeries(_ series: PriceTrendSeries) {
        guard !series.points.isEmpty else {
            drawCenteredText("暂无走势数据", color: .secondaryLabelColor)
            return
        }

        let plotRect = plotBounds()
        drawGrid(in: plotRect)

        let lineColor = trendColor(for: series.changeRate)
        let coordinates = pointCoordinates(for: series, in: plotRect)

        if coordinates.count >= 2 {
            let fillPath = NSBezierPath()
            fillPath.move(to: NSPoint(x: coordinates[0].x, y: plotRect.maxY))
            for coord in coordinates {
                fillPath.line(to: coord)
            }
            fillPath.line(to: NSPoint(x: coordinates[coordinates.count - 1].x, y: plotRect.maxY))
            fillPath.close()

            if let gradient = NSGradient(
                starting: lineColor.withAlphaComponent(0.20),
                ending: lineColor.withAlphaComponent(0.01)
            ) {
                gradient.draw(in: fillPath, angle: 90)
            }

            let linePath = NSBezierPath()
            linePath.move(to: coordinates[0])
            for coord in coordinates.dropFirst() {
                linePath.line(to: coord)
            }
            linePath.lineWidth = 1.6
            linePath.lineJoinStyle = .round
            linePath.lineCapStyle = .round
            lineColor.setStroke()
            linePath.stroke()
        } else if let only = coordinates.first {
            let flatPath = NSBezierPath()
            flatPath.move(to: NSPoint(x: plotRect.minX, y: only.y))
            flatPath.line(to: NSPoint(x: plotRect.maxX, y: only.y))
            flatPath.lineWidth = 1.4
            lineColor.withAlphaComponent(0.7).setStroke()
            flatPath.stroke()
        }

        if let hoveredIndex, hoveredIndex < coordinates.count {
            let coord = coordinates[hoveredIndex]
            let guide = NSBezierPath()
            guide.move(to: NSPoint(x: coord.x, y: plotRect.minY - 4))
            guide.line(to: NSPoint(x: coord.x, y: plotRect.maxY + 4))
            guide.lineWidth = 1
            guide.setLineDash([2.5, 2.5], count: 2, phase: 0)
            NSColor.secondaryLabelColor.withAlphaComponent(0.55).setStroke()
            guide.stroke()

            drawMarker(at: coord, color: lineColor, radius: 3.4, ring: true)
        } else if let last = coordinates.last {
            drawMarker(at: last, color: lineColor, radius: 2.6, ring: false)
        }
    }

    private func drawGrid(in rect: NSRect) {
        NSColor.separatorColor.withAlphaComponent(0.30).setStroke()
        for fraction in [0.0, 0.5, 1.0] {
            let y = rect.minY + rect.height * CGFloat(fraction)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: rect.minX, y: y))
            path.line(to: NSPoint(x: rect.maxX, y: y))
            path.lineWidth = 0.6
            path.setLineDash([2, 3], count: 2, phase: 0)
            path.stroke()
        }
    }

    private func drawMarker(at center: NSPoint, color: NSColor, radius: CGFloat, ring: Bool) {
        if ring {
            let halo = NSBezierPath(ovalIn: NSRect(
                x: center.x - radius - 2,
                y: center.y - radius - 2,
                width: (radius + 2) * 2,
                height: (radius + 2) * 2
            ))
            color.withAlphaComponent(0.22).setFill()
            halo.fill()
        }
        let dot = NSBezierPath(ovalIn: NSRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        ))
        color.setFill()
        dot.fill()
    }

    private func pointCoordinates(for series: PriceTrendSeries, in rect: NSRect) -> [NSPoint] {
        let count = series.points.count
        let span = series.maxPrice - series.minPrice
        return series.points.enumerated().map { index, point in
            let x: CGFloat
            if count <= 1 {
                x = rect.midX
            } else {
                x = rect.minX + rect.width * CGFloat(index) / CGFloat(count - 1)
            }
            let y: CGFloat
            if span <= 0.0001 {
                y = rect.midY
            } else {
                let ratio = CGFloat((point.price - series.minPrice) / span)
                y = rect.maxY - ratio * rect.height
            }
            return NSPoint(x: x, y: y)
        }
    }

    private func trendColor(for changeRate: Double) -> NSColor {
        if changeRate > 0.0001 {
            return .systemRed
        }
        if changeRate < -0.0001 {
            return .systemGreen
        }
        return .systemOrange
    }
}

@MainActor
private final class PriceTrendMenuView: NSView {
    static let minimumWidth: CGFloat = 320
    static let preferredHeight: CGFloat = 186

    private static let leadingInset: CGFloat = 30
    private static let trailingInset: CGFloat = 16

    var onSelectPeriod: ((PriceTrendPeriod) -> Void)?

    private let titleLabel = NSTextField(labelWithString: "历史价格走势")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let periodControl: NSSegmentedControl
    private let canvasView = PriceTrendCanvasView()
    private let startLabel = NSTextField(labelWithString: "")
    private let rangeLabel = NSTextField(labelWithString: "")
    private let endLabel = NSTextField(labelWithString: "")

    private var currentState: PriceTrendState = .loading

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        let titles = PriceTrendPeriod.allCases.map(\.title)
        periodControl = NSSegmentedControl(labels: titles, trackingMode: .selectOne, target: nil, action: nil)
        super.init(frame: frameRect)
        autoresizingMask = [.width]
        setupSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutContent()
    }

    override func layout() {
        super.layout()
        layoutContent()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let superviewWidth = superview?.bounds.width,
           superviewWidth >= Self.minimumWidth,
           abs(frame.width - superviewWidth) > 0.5 {
            setFrameSize(NSSize(width: superviewWidth, height: Self.preferredHeight))
        } else {
            layoutContent()
        }
    }

    func setSelectedPeriod(_ period: PriceTrendPeriod) {
        if let index = PriceTrendPeriod.allCases.firstIndex(of: period) {
            periodControl.selectedSegment = index
        }
    }

    func update(state: PriceTrendState) {
        currentState = state
        canvasView.update(state: state)
        renderSummary(hoveredPoint: nil)
        renderFooter()
    }

    private func setupSubviews() {
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        addSubview(titleLabel)

        summaryLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        summaryLabel.alignment = .right
        summaryLabel.lineBreakMode = .byTruncatingHead
        addSubview(summaryLabel)

        periodControl.controlSize = .small
        periodControl.segmentStyle = .rounded
        periodControl.segmentDistribution = .fillEqually
        periodControl.target = self
        periodControl.action = #selector(periodChanged)
        addSubview(periodControl)

        canvasView.onHoverPoint = { [weak self] point in
            self?.renderSummary(hoveredPoint: point)
        }
        addSubview(canvasView)

        let footerFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        [startLabel, rangeLabel, endLabel].forEach {
            $0.font = footerFont
            $0.textColor = .secondaryLabelColor
            addSubview($0)
        }
        startLabel.alignment = .left
        rangeLabel.alignment = .center
        endLabel.alignment = .right

        layoutContent()
    }

    private func layoutContent() {
        let leading = Self.leadingInset
        let trailing = Self.trailingInset
        let contentWidth = max(180, bounds.width - leading - trailing)

        let titleWidth: CGFloat = 104
        titleLabel.frame = NSRect(x: leading, y: 7, width: titleWidth, height: 18)
        summaryLabel.frame = NSRect(
            x: leading + titleWidth + 6,
            y: 7,
            width: max(80, contentWidth - titleWidth - 6),
            height: 18
        )

        periodControl.frame = NSRect(x: leading, y: 31, width: contentWidth, height: 22)
        canvasView.frame = NSRect(x: leading, y: 61, width: contentWidth, height: 98)

        let footerY: CGFloat = 164
        let sideWidth: CGFloat = 76
        startLabel.frame = NSRect(x: leading, y: footerY, width: sideWidth, height: 15)
        rangeLabel.frame = NSRect(
            x: leading + sideWidth,
            y: footerY,
            width: max(80, contentWidth - sideWidth * 2),
            height: 15
        )
        endLabel.frame = NSRect(
            x: leading + contentWidth - sideWidth,
            y: footerY,
            width: sideWidth,
            height: 15
        )
    }

    @objc private func periodChanged() {
        let index = periodControl.selectedSegment
        guard index >= 0, index < PriceTrendPeriod.allCases.count else { return }
        onSelectPeriod?(PriceTrendPeriod.allCases[index])
    }

    private func renderSummary(hoveredPoint: PricePoint?) {
        if let hoveredPoint {
            summaryLabel.textColor = .labelColor
            summaryLabel.stringValue = String(format: "%@  %.2f 元/克", hoveredPoint.detailLabel, hoveredPoint.price)
            return
        }

        guard case .loaded(let series) = currentState else {
            summaryLabel.textColor = .secondaryLabelColor
            summaryLabel.stringValue = ""
            return
        }

        let sign = series.changeRate > 0 ? "+" : ""
        summaryLabel.stringValue = String(format: "%@  %@%.2f%%", series.period.title, sign, series.changeRate)
        if series.changeRate > 0.0001 {
            summaryLabel.textColor = .systemRed
        } else if series.changeRate < -0.0001 {
            summaryLabel.textColor = .systemGreen
        } else {
            summaryLabel.textColor = .secondaryLabelColor
        }
    }

    private func renderFooter() {
        guard case .loaded(let series) = currentState,
              let first = series.points.first,
              let last = series.points.last else {
            startLabel.stringValue = ""
            rangeLabel.stringValue = ""
            endLabel.stringValue = ""
            return
        }

        startLabel.stringValue = first.axisLabel
        rangeLabel.stringValue = String(format: "高 %.2f · 低 %.2f", series.maxPrice, series.minPrice)
        endLabel.stringValue = last.axisLabel
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let service = QuoteService()
    private let trendService = PriceTrendService()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let buyItem = NSMenuItem(title: "买入价格  --.-- 元/克", action: nil, keyEquivalent: "")
    private let sellItem = NSMenuItem(title: "赎回价格  --.-- 元/克", action: nil, keyEquivalent: "")
    private let changeItem = NSMenuItem(title: "当日涨跌  --", action: nil, keyEquivalent: "")
    private let timeItem = NSMenuItem(title: "银行时间  --:--:--", action: nil, keyEquivalent: "")
    private let stateItem = NSMenuItem(title: "正在获取行情…", action: nil, keyEquivalent: "")
    private let trendView = PriceTrendMenuView(
        frame: NSRect(
            x: 0,
            y: 0,
            width: PriceTrendMenuView.minimumWidth,
            height: PriceTrendMenuView.preferredHeight
        )
    )
    private let trendMenuItem = NSMenuItem()
    private let hidePriceItem = NSMenuItem(title: "隐藏状态栏金价", action: #selector(toggleHideStatusBarPrice), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "登录时启动", action: #selector(toggleLoginItem), keyEquivalent: "")

    private var bankItems: [GoldProduct.ID: NSMenuItem] = [:]
    private var refreshTimer: Timer?
    private var lastQuotes: [GoldProduct.ID: Quote] = [:]
    private var activeRequest: URLSessionDataTask?
    private var activeRequestID: UUID?
    private var activeRequestProductID: GoldProduct.ID?
    private var failureCounts: [GoldProduct.ID: Int] = [:]

    private var trendCache: [TrendCacheKey: PriceTrendSeries] = [:]
    private var activeTrendRequest: URLSessionDataTask?
    private var activeTrendRequestID: UUID?
    private var activeTrendKey: TrendCacheKey?

    private var selectedProductID: GoldProduct.ID = .zheshang
    private var selectedTrendPeriod: PriceTrendPeriod = .month1
    private var isStatusBarPriceHidden = false

    private static let hideStatusBarPriceKey = "hideStatusBarPrice"
    private static let selectedTrendPeriodKey = "selectedTrendPeriod"

    private var selectedProduct: GoldProduct {
        GoldProduct.product(for: selectedProductID) ?? GoldProduct.all[0]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        selectedProductID = initialProductID()
        selectedTrendPeriod = initialTrendPeriod()
        isStatusBarPriceHidden = initialHideStatusBarPrice()
        configureStatusItem()
        configureMenu()
        showSelectedProduct()
        updateLoginItemState()
        if CommandLine.arguments.contains("--ui-test-switch-to-icbc") {
            selectProduct(.icbc, persist: false)
        } else {
            refreshQuote()
            refreshTrend(force: false)
        }
        let timer = Timer(
            timeInterval: AppConfig.refreshInterval,
            target: self,
            selector: #selector(refreshQuote),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--ui-test-") }) {
            perform(#selector(openMenuForUITest), with: nil, afterDelay: 2)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        cancelActiveRequest()
        cancelActiveTrendRequest()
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
        trendView.setSelectedPeriod(selectedTrendPeriod)
        trendView.onSelectPeriod = { [weak self] period in
            self?.selectTrendPeriod(period)
        }
        trendMenuItem.view = trendView
        menu.addItem(trendMenuItem)

        menu.addItem(.separator())
        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(refreshNow), keyEquivalent: "r")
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

        syncTrendViewWidth()
    }

    func menuWillOpen(_ menu: NSMenu) {
        showSelectedProduct()
        updateLoginItemState()
        syncTrendViewWidth()
        refreshTrend(force: false)
    }

    private func syncTrendViewWidth() {
        trendView.setFrameSize(NSSize(width: PriceTrendMenuView.minimumWidth, height: PriceTrendMenuView.preferredHeight))
        menu.update()
        let targetWidth = max(PriceTrendMenuView.minimumWidth, menu.size.width)
        trendView.setFrameSize(NSSize(width: targetWidth, height: PriceTrendMenuView.preferredHeight))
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
        cancelActiveTrendRequest()
        selectedProductID = id
        if persist {
            UserDefaults.standard.set(id.rawValue, forKey: "selectedProductID")
        }
        showSelectedProduct()
        refreshQuote()
        refreshTrend(force: false)
    }

    private func selectTrendPeriod(_ period: PriceTrendPeriod) {
        guard period != selectedTrendPeriod else { return }
        selectedTrendPeriod = period
        UserDefaults.standard.set(period.rawValue, forKey: Self.selectedTrendPeriodKey)
        trendView.setSelectedPeriod(period)
        cancelActiveTrendRequest()
        renderTrendFromCacheOrLoading()
        refreshTrend(force: false)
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

    private func initialTrendPeriod() -> PriceTrendPeriod {
        guard let stored = UserDefaults.standard.string(forKey: Self.selectedTrendPeriodKey),
              let period = PriceTrendPeriod(rawValue: stored) else {
            return .month1
        }
        return period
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
        renderTrendFromCacheOrLoading()
        renderStatusBar()
    }

    @objc private func refreshNow() {
        refreshQuote()
        refreshTrend(force: true)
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
            case .failure(let error):
                self.failureCounts[product.id, default: 0] += 1
                guard self.selectedProductID == product.id else { return }
                self.renderFailure(product: product, error: error)
            }
            self.renderStatusBar()
        }
    }

    private func renderTrendFromCacheOrLoading() {
        let key = TrendCacheKey(productID: selectedProduct.id, period: selectedTrendPeriod)
        trendView.setSelectedPeriod(selectedTrendPeriod)
        if let cached = trendCache[key] {
            trendView.update(state: .loaded(cached))
        } else {
            trendView.update(state: .loading)
        }
    }

    private func refreshTrend(force: Bool) {
        let product = selectedProduct
        let period = selectedTrendPeriod
        let key = TrendCacheKey(productID: product.id, period: period)

        if !force,
           let cached = trendCache[key],
           Date().timeIntervalSince(cached.fetchedAt) < period.cacheTTL {
            trendView.update(state: .loaded(cached))
            return
        }

        if activeTrendKey == key, !force {
            return
        }

        cancelActiveTrendRequest()
        if trendCache[key] == nil {
            trendView.update(state: .loading)
        }

        let requestID = UUID()
        activeTrendRequestID = requestID
        activeTrendKey = key
        activeTrendRequest = trendService.fetch(product: product, period: period) { [weak self] result in
            guard let self else { return }
            guard self.activeTrendRequestID == requestID else { return }
            self.activeTrendRequest = nil
            self.activeTrendRequestID = nil
            self.activeTrendKey = nil

            let isCurrent = self.selectedProductID == product.id && self.selectedTrendPeriod == period
            switch result {
            case .success(let series):
                self.trendCache[key] = series
                if isCurrent {
                    self.trendView.update(state: .loaded(series))
                }
            case .failure:
                if isCurrent, self.trendCache[key] == nil {
                    self.trendView.update(state: .failed("走势加载失败，请点击立即刷新"))
                }
            }
        }
    }

    private func cancelActiveRequest() {
        activeRequestID = nil
        activeRequestProductID = nil
        activeRequest?.cancel()
        activeRequest = nil
    }

    private func cancelActiveTrendRequest() {
        activeTrendRequestID = nil
        activeTrendKey = nil
        activeTrendRequest?.cancel()
        activeTrendRequest = nil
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

private final class ProbeResultBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: Result<Value, Error>?

    func store(_ result: Result<Value, Error>) {
        lock.lock()
        storedResult = result
        lock.unlock()
    }

    func result() -> Result<Value, Error>? {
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

        let intradayFixture = """
        {"resultData":{"code":"00000000","data":{"dataList":[{"goldPriceTime":"2026-12-14 09:00:00","goldPrice":"800.00"},{"goldPriceTime":"2026-12-14 10:30:00","goldPrice":"808.00"}]}},"success":true}
        """
        guard case .success(let intradaySeries) = PriceTrendService.decode(
            data: Data(intradayFixture.utf8),
            period: .today
        ),
              intradaySeries.points.count == 2,
              intradaySeries.points[0] == PricePoint(axisLabel: "09:00", detailLabel: "12-14 09:00", price: 800.00),
              intradaySeries.points[1] == PricePoint(axisLabel: "10:30", detailLabel: "12-14 10:30", price: 808.00),
              intradaySeries.minPrice == 800.00,
              intradaySeries.maxPrice == 808.00,
              abs(intradaySeries.changeRate - 1.0) < 0.0001 else {
            fputs("self-test: intraday trend decode failed\n", stderr)
            return 1
        }

        let klineFixture = """
        {"resultData":{"code":"00000000","data":{"raisePercent":"-0.0526","line":[{"date":"20261114","price":"835.96"},{"date":"20261214","price":"792.00"}]}},"success":true}
        """
        guard case .success(let klineSeries) = PriceTrendService.decode(
            data: Data(klineFixture.utf8),
            period: .month1
        ),
              klineSeries.points.count == 2,
              klineSeries.points[0] == PricePoint(axisLabel: "11-14", detailLabel: "2026-11-14", price: 835.96),
              klineSeries.points[1] == PricePoint(axisLabel: "12-14", detailLabel: "2026-12-14", price: 792.00),
              klineSeries.minPrice == 792.00,
              klineSeries.maxPrice == 835.96,
              abs(klineSeries.changeRate - (-5.26)) < 0.0001 else {
            fputs("self-test: kline trend decode failed\n", stderr)
            return 1
        }

        let emptyTrendFixture = """
        {"resultData":{"code":"00000000","data":{"line":[]}},"success":true}
        """
        guard case .failure = PriceTrendService.decode(data: Data(emptyTrendFixture.utf8), period: .month1) else {
            fputs("self-test: empty trend handling failed\n", stderr)
            return 1
        }

        print("self-test: passed")
        return 0
    }

    static func runProbe() -> Int32 {
        var quoteOutputs: [[String: Any]] = []

        for product in GoldProduct.all {
            let quote: Quote
            switch fetchQuote(for: product) {
            case .success(let value):
                quote = value
            case .failure(let error):
                fputs("probe failed for \(product.name): \(error.localizedDescription)\n", stderr)
                return 1
            }

            let todayTrend: PriceTrendSeries
            switch fetchTrend(for: product, period: .today) {
            case .success(let value):
                todayTrend = value
            case .failure(let error):
                fputs("probe intraday trend failed for \(product.name): \(error.localizedDescription)\n", stderr)
                return 1
            }

            let monthTrend: PriceTrendSeries
            switch fetchTrend(for: product, period: .month1) {
            case .success(let value):
                monthTrend = value
            case .failure(let error):
                fputs("probe monthly trend failed for \(product.name): \(error.localizedDescription)\n", stderr)
                return 1
            }

            quoteOutputs.append([
                "product": product.name,
                "productSku": product.productSKU,
                "buyPrice": quote.buyPrice,
                "sellPrice": quote.sellPrice,
                "changeAmount": quote.changeAmount,
                "changeRate": quote.changeRate,
                "sourceTime": ISO8601DateFormatter().string(from: quote.sourceTime),
                "marketClosed": quote.isMarketClosed,
                "stale": quote.isStale,
                "todayTrendPoints": todayTrend.points.count,
                "month1TrendPoints": monthTrend.points.count,
                "month1ChangeRate": monthTrend.changeRate
            ])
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
        let resultBox = ProbeResultBox<Quote>()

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

    private static func fetchTrend(
        for product: GoldProduct,
        period: PriceTrendPeriod
    ) -> Result<PriceTrendSeries, Error> {
        let semaphore = DispatchSemaphore(value: 0)
        let resultBox = ProbeResultBox<PriceTrendSeries>()

        URLSession.shared.dataTask(with: PriceTrendService.makeRequest(for: product, period: period)) { data, response, error in
            let result = PriceTrendService.makeResult(
                data: data,
                response: response,
                error: error,
                period: period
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
