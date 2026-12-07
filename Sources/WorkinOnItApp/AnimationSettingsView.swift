import AppKit
import WorkinOnItCore

@MainActor
final class AnimationSettingsView: NSStackView {
    private let library: AnimationLibrary
    private let onChange: (() -> Void)?
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)

    init(library: AnimationLibrary, onChange: (() -> Void)? = nil) {
        self.library = library
        self.onChange = onChange
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .firstBaseline
        spacing = 10

        picker.target = self
        picker.action = #selector(selectAnimation)
        picker.setAccessibilityLabel("Screensaver Animation")
        picker.widthAnchor.constraint(equalToConstant: 230).isActive = true

        let install = NSButton(title: "Install…", target: self, action: #selector(choosePackage))
        addArrangedSubview(NSTextField(labelWithString: "Animation"))
        addArrangedSubview(picker)
        addArrangedSubview(install)
        reload()
    }

    required init?(coder: NSCoder) { nil }

    func reload() {
        picker.removeAllItems()
        for package in library.packages {
            var title = package.isBuiltIn ? "\(package.name) (Built-in)" : package.name
            while picker.item(withTitle: title) != nil {
                title += " (\(package.id))"
            }
            picker.addItem(withTitle: title)
            picker.lastItem?.representedObject = package.id
        }
        if let id = library.selected?.id,
           let item = picker.itemArray.first(where: { $0.representedObject as? String == id }) {
            picker.select(item)
        }
        picker.isEnabled = !picker.itemArray.isEmpty
    }

    @objc private func selectAnimation() {
        guard let id = picker.selectedItem?.representedObject as? String,
              let package = library.packages.first(where: { $0.id == id })
        else { return }
        library.select(package)
        onChange?()
    }

    @objc private func choosePackage() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = "Install Animation Package"
        panel.prompt = "Install"
        panel.message = "Choose an animation package folder containing manifest.json and index.html."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let directory = panel.url else { return }
            self?.prepareInstall(from: directory)
        }
    }

    private func prepareInstall(from directory: URL) {
        do {
            let package = try library.candidate(from: directory)
            guard library.isInstalled(package) else {
                finishInstall(package, replacing: false)
                return
            }
            guard let window else { return }
            let alert = NSAlert()
            alert.messageText = "Replace installed animation?"
            alert.informativeText = "An installed animation already uses the ID \"\(package.id)\". Replacing it will overwrite its files."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.finishInstall(package, replacing: true)
                }
            }
        } catch {
            showInstallError(error)
        }
    }

    private func finishInstall(_ package: AnimationPackage, replacing: Bool) {
        do {
            let installed = try library.install(package, replacing: replacing)
            library.select(installed)
            reload()
            onChange?()
        } catch {
            showInstallError(error)
        }
    }

    private func showInstallError(_ error: any Error) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Unable to Install Animation"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }
}
