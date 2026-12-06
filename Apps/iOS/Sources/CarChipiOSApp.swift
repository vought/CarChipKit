// CarChip for iPhone/iPad: proof of concept. An iPhone can't talk to the CarChip over USB,
// so this app shows trips from downloads made on a Mac (.carchip.json), imported with the
// "Import downloads…" button or dropped into the app's folder in the Files app.
// The screens are the shared CarChipUI module.
import SwiftUI
import CarChipUI

@main
struct CarChipiOSApp: App {
    @State private var model = AppModel(connector: nil)

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}
