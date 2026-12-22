import UIKit
import WebKit

/// "Share quotation" from the 3D layout map. The web page makes the quotation
/// and posts its public link (webkit.messageHandlers.mconnectQuotation). The
/// app prints that page to an A4 PDF off screen and opens the share sheet with
/// the PDF and a short message, so staff can send it on WhatsApp. If the PDF
/// can't be made, WhatsApp still opens with the link.
@MainActor
final class LayoutQuotationShare: NSObject, WKNavigationDelegate {
    struct Request {
        let url: URL
        let text: String
        let phone: String?
        let quotationNo: String
    }

    private static var active: LayoutQuotationShare?

    private let request: Request
    private let webView: WKWebView
    private var finished = false
    private var overlay: UIView?

    private init(request: Request) {
        self.request = request
        // A4 width so the page lays out exactly as it prints.
        self.webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 794, height: 1123), configuration: WKWebViewConfiguration())
        super.init()
        webView.navigationDelegate = self
    }

    static func share(_ request: Request) {
        // One at a time: a second tap while the PDF is being made does nothing.
        guard active == nil else { return }
        let job = LayoutQuotationShare(request: request)
        active = job
        job.showPreparing()
        job.webView.load(URLRequest(url: request.url))
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak job] in job?.finish(pdf: nil) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Give the logo a moment to paint before printing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.finished else { return }
            self.finish(pdf: self.renderPDF())
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(pdf: nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(pdf: nil)
    }

    /// Paginated A4 PDF through the print renderer (same pages the web's Download PDF gives).
    private func renderPDF() -> URL? {
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(webView.viewPrintFormatter(), startingAtPageAt: 0)
        let paper = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
        let margin: CGFloat = 26 // ~9 mm, matches the page's @page margin
        renderer.setValue(paper, forKey: "paperRect")
        renderer.setValue(paper.insetBy(dx: margin, dy: margin), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, paper, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for page in 0..<renderer.numberOfPages {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: page, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        guard data.length > 0 else { return nil }
        let safe = request.quotationNo.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).inverted).joined(separator: "_")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Quotation-\(safe.isEmpty ? "quotation" : safe).pdf")
        do {
            try data.write(to: file, options: .atomic)
            return file
        } catch {
            return nil
        }
    }

    private func finish(pdf: URL?) {
        guard !finished else { return }
        finished = true
        webView.stopLoading()
        webView.navigationDelegate = nil
        overlay?.removeFromSuperview()
        overlay = nil
        if let pdf {
            presentShareSheet(items: [pdf, request.text])
        } else {
            openWhatsAppLink()
        }
        if Self.active === self { Self.active = nil }
    }

    private func openWhatsAppLink() {
        var components = URLComponents(string: "https://wa.me/\(request.phone.map { "91\($0)" } ?? "")")
        components?.queryItems = [URLQueryItem(name: "text", value: request.text)]
        if let url = components?.url { UIApplication.shared.open(url) }
    }

    private func presentShareSheet(items: [Any]) {
        guard let presenter = Self.topViewController() else { return openWhatsAppLink() }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = presenter.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 40, width: 1, height: 1)
        presenter.present(sheet, animated: true)
    }

    /// "Preparing quotation PDF…" over the map until the share sheet opens.
    private func showPreparing() {
        guard let window = Self.keyWindow() else { return }
        let dim = UIView(frame: window.bounds)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.25)

        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 14

        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let label = UILabel()
        label.text = "Preparing quotation PDF…"
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .label

        let row = UIStackView(arrangedSubviews: [spinner, label])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.spacing = 10
        row.alignment = .center
        card.addSubview(row)
        dim.addSubview(card)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: dim.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: dim.centerYAnchor),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
        ])
        window.addSubview(dim)
        overlay = dim
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .windows.first { $0.isKeyWindow }
    }

    private static func topViewController() -> UIViewController? {
        var top = keyWindow()?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
