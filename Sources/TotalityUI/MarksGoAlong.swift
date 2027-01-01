import SwiftUI

public extension View {
    /// Before a doc goes where others read it, whether the person's own highlights and notes go too. Keeping
    /// them private comes first.
    func asksAboutMarks(isPresented: Binding<Bool>, answer: @escaping (_ share: Bool) -> Void) -> some View {
        confirmationDialog("Do your marks go along?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Keep them private") { answer(false) }
            Button("Share my marks") { answer(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Shared highlights and notes can be read by everyone who can open the doc.")
        }
    }
}
