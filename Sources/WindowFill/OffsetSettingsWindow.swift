import AppKit

final class OffsetSettingsWindow: NSWindowController, NSWindowDelegate {
    private let leftField: NSTextField
    private let rightField: NSTextField
    private let feedback: NSTextField
    private let onSave: (Double, Double) -> Void
    private let onClose: () -> Void

    init(left: CGFloat, right: CGFloat, targetName: String?,
         onSave: @escaping (Double, Double) -> Void, onClose: @escaping () -> Void) {
        leftField = NSTextField(string: String(Double(left)))
        rightField = NSTextField(string: String(Double(right)))
        feedback = NSTextField(wrappingLabelWithString: targetName.map { "Save to update the filled window in \($0)." }
            ?? "Saved offsets apply the next time you use Fill.")
        self.onSave = onSave
        self.onClose = onClose

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 184),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "WindowFill Offsets"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()

        leftField.setAccessibilityLabel("Left offset in points")
        rightField.setAccessibilityLabel("Right offset in points")
        leftField.nextKeyView = rightField
        rightField.nextKeyView = leftField

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Left edge"), leftField, NSTextField(labelWithString: "pt")],
            [NSTextField(labelWithString: "Right edge"), rightField, NSTextField(labelWithString: "pt")]
        ])
        grid.column(at: 1).width = 100
        grid.rowSpacing = 8
        grid.columnSpacing = 8

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelEditing))
        cancel.keyEquivalent = "\u{1b}"
        let save = NSButton(title: "Save", target: self, action: #selector(saveOffsets))
        save.keyEquivalent = "\r"
        window.defaultButtonCell = save.cell as? NSButtonCell

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.setViews([cancel, save], in: .trailing)

        feedback.textColor = .secondaryLabelColor
        let layout = NSStackView(views: [grid, feedback, buttons])
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 14
        layout.translatesAutoresizingMaskIntoConstraints = false
        if let content = window.contentView {
            content.addSubview(layout)
            NSLayoutConstraint.activate([
                layout.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                layout.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
                layout.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                feedback.widthAnchor.constraint(equalTo: layout.widthAnchor),
                buttons.widthAnchor.constraint(equalTo: layout.widthAnchor)
            ])
        }
        window.initialFirstResponder = leftField
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }

    @objc private func cancelEditing() {
        close()
    }

    @objc private func saveOffsets() {
        func offset(from field: NSTextField) -> Double? {
            let text = field.currentEditor()?.string ?? field.stringValue
            guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  value.isFinite, value >= 0 else { return nil }
            return value
        }
        guard let left = offset(from: leftField), let right = offset(from: rightField) else {
            feedback.stringValue = "Enter a number of points, zero or greater, for each edge."
            feedback.textColor = .systemRed
            return
        }
        onSave(left, right)
        close()
    }
}
