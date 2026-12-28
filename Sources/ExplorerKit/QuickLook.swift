import AppKit
import Quartz

/// Quick Look: the space bar shows the selected files, and the arrow keys go on to the next ones.
extension ExplorerViewController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    @objc func quickLook(_ sender: Any?) {
        guard let p = QLPreviewPanel.shared() else { return }
        if p.isVisible { p.orderOut(nil) } else if !selection.isEmpty { p.makeKeyAndOrderFront(nil) }
    }
    func updateQuickLook() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let p = QLPreviewPanel.shared(), p.isVisible, p.dataSource === self else { return }
        p.reloadData()
    }
    public override func acceptsPreviewPanelControl(_ p: QLPreviewPanel!) -> Bool { true }
    public override func beginPreviewPanelControl(_ p: QLPreviewPanel!) { p.dataSource = self; p.delegate = self }
    public override func endPreviewPanelControl(_ p: QLPreviewPanel!) { p.dataSource = nil; p.delegate = nil }
    public func numberOfPreviewItems(in p: QLPreviewPanel!) -> Int { selection.count }
    public func previewPanel(_ p: QLPreviewPanel!, previewItemAt i: Int) -> QLPreviewItem! {
        let s = selection
        guard s.indices.contains(i), let u = local(s[i]) else { return nil }
        // Quick Look cannot read these, so it gets a picture of them.
        return (AstroFile.isOne(s[i]) ? AstroPicture.glance(u) { [weak self] in self?.updateQuickLook() } : u) as NSURL?
    }
    public func previewPanel(_ p: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // Up and down move through the list; left and right stay with the panel, for several files.
        guard event.type == .keyDown, [125, 126].contains(event.keyCode) || (layout != .details && [123, 124].contains(event.keyCode)) else { return false }
        listView.keyDown(with: event); return true
    }
}
