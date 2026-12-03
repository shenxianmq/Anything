import AppKit
import Foundation
import QuickLookUI

@MainActor
public final class QuickLookController: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    public var previewURLProvider: (() -> URL?)?
    public var onKeyEvent: ((NSEvent) -> Bool)?

    public var currentPreviewURL: URL? {
        previewURLProvider?()
    }

    public init(previewURLProvider: (() -> URL?)? = nil) {
        self.previewURLProvider = previewURLProvider
        super.init()
    }

    public func refreshPanelIfVisible() {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let qlPanel = QLPreviewPanel.shared(),
              qlPanel.isVisible else {
            return
        }
        qlPanel.reloadData()
        qlPanel.refreshCurrentPreviewItem()
    }

    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        currentPreviewURL == nil ? 0 : 1
    }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard index == 0, let url = currentPreviewURL else {
            return nil
        }
        return url as NSURL
    }

    public func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event else { return false }
        return onKeyEvent?(event) ?? false
    }
}
