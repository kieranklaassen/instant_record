import SwiftUI

struct PlaceView: View {
    let name: String

    var body: some View {
        Text("Swift place \(name.isEmpty ? "home" : name)")
    }
}
