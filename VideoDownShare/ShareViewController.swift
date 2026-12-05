import UIKit
import UniformTypeIdentifiers

/// Receives a link from the share sheet, queues it for the app and tries to open the app.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let openButton = UIButton(type: .system)
    private let doneButton = UIButton(type: .system)
    private var link: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        buildLayout()
        Task { await receiveLink() }
    }

    private func buildLayout() {
        titleLabel.text = "VideoDown"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.text = "Reading link…"
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        spinner.startAnimating()

        openButton.setTitle("Open VideoDown", for: .normal)
        openButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        openButton.addTarget(self, action: #selector(openTapped), for: .touchUpInside)
        openButton.isHidden = true
        doneButton.setTitle("Done", for: .normal)
        doneButton.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleLabel, spinner, statusLabel, openButton, doneButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
    }

    private func receiveLink() async {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        var found: String?
        search: for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier),
                   let url = loaded as? URL ?? (loaded as? Data).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }) {
                    found = url.absoluteString
                    break search
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier),
                   let text = loaded as? String, let link = Self.firstLink(in: text) {
                    found = link
                    break search
                }
            }
        }
        spinner.stopAnimating()
        guard let found else {
            statusLabel.text = "No link was found in the shared content."
            return
        }
        link = found
        SharedLinkQueue.enqueue(found)
        statusLabel.text = "Link queued. Opening VideoDown…"
        openButton.isHidden = false
        openMainApp()
    }

    private static func firstLink(in text: String) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.firstMatch(in: text, range: range)?.url?.absoluteString
    }

    @objc private func openTapped() {
        openMainApp()
    }

    @objc private func doneTapped() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Extensions cannot call UIApplication.open directly; the host app's UIApplication sits in the responder chain.
    private func openMainApp() {
        guard let link, let url = SharedLinkQueue.openURL(for: link) else { return }
        let selector = sel_registerName("openURL:")
        var responder: UIResponder? = self
        while let current = responder {
            if current !== self, current.responds(to: selector) {
                current.perform(selector, with: url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.extensionContext?.completeRequest(returningItems: nil)
                }
                return
            }
            responder = current.next
        }
        statusLabel.text = "Link queued. Open VideoDown to download it."
    }
}
