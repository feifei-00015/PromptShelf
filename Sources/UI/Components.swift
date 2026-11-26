import SwiftUI

struct PaneHeader<Accessory: View>: View {
    let title: String
    let systemImage: String
    let accessory: Accessory

    init(_ title: String, systemImage: String, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.systemImage = systemImage
        self.accessory = accessory()
    }

    var body: some View {
        HStack {
            Label(title, systemImage: systemImage).font(.headline)
            Spacer()
            accessory
        }
        .padding(.horizontal, 12).frame(height: 54)
    }
}

struct ModePicker: View {
    @ObservedObject var model: LibraryViewModel

    var body: some View {
        Picker("右侧区域", selection: Binding(get: { model.workbenchMode }, set: { model.setWorkbenchMode($0) })) {
            Text("版本树").tag(false)
            Text("工作台").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 150)
    }
}
