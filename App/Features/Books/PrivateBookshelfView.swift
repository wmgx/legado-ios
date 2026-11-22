import LocalAuthentication
import SwiftUI

struct PrivateBookshelfView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("bookshelfSort") private var bookshelfSort = "read"
    @EnvironmentObject private var library: BookLibraryModel

    var body: some View {
        PrivateBookGate(isShelf: true) { access in
            let books = BookLibraryModel.sortedShelf(library.privateBooks(unlocked: access.hasUnlocked), by: bookshelfSort)
            Group {
                if books.isEmpty {
                    VStack(spacing: 0) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 48)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Text("还没有私密书籍")
                            .font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
                            .padding(.top, 12)
                        Text("在书架长按书籍，选择「移入私密书架」")
                            .font(.system(size: 15)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 6)
                    }
                    .padding(.horizontal, 32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ReadingTheme.canvas)
                } else {
                    ScrollView {
                        BookshelfItems(books: books)
                            .padding(.horizontal, 20).padding(.bottom, 32)
                            .frame(maxWidth: 1000).frame(maxWidth: .infinity)
                    }
                    .background(ReadingTheme.canvas)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: books.map(\.id))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        access.lock()
                        dismiss()
                    } label: {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 17)).foregroundStyle(.primary)
                    }
                    .accessibilityLabel("锁定")
                }
            }
        }
        .navigationTitle("私密书架")
        .navigationBarTitleDisplayMode(.inline)
        .readingTabBarHidden()
    }
}

@MainActor
final class PrivateBookAccess: ObservableObject {
    static weak var shelfSession: PrivateBookAccess?
    static let exitReader = Notification.Name("PrivateBookAccess.exitReader")
    @Published private(set) var isUnlocked = false
    @Published private(set) var hasUnlocked = false
    var isReading = false
    private var ended = false
    private var context: LAContext?
    private var shield: UIWindow?
    private var shieldGeneration = 0

    func unlock(onFailure: @escaping @MainActor () -> Void) {
        guard !ended, context == nil, !isUnlocked else { return }
        let context = LAContext()
        self.context = context
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            finish(context, error: error, onFailure: onFailure)
            return
        }
        Task { [weak self] in
            do {
                let success = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁私密书架")
                self?.finish(context, error: success ? nil : LAError(.authenticationFailed), onFailure: onFailure)
            } catch {
                self?.finish(context, error: error, onFailure: onFailure)
            }
        }
    }

    private func finish(_ context: LAContext, error: Error?, onFailure: () -> Void) {
        guard self.context === context else { return }
        self.context = nil
        if let error {
            ended = true
            onFailure()
            removeShield(animated: true)
            let code = (error as? LAError)?.code
            switch code {
            case .userCancel, .systemCancel, .appCancel: return
            default:
                let message = code == .passcodeNotSet
                    ? "请先在系统设置中开启锁屏密码" : "未能解锁私密书架"
                Toast.reportFailure(message, category: "私密书架", subject: "解锁私密书架",
                                    reason: "LAError \((error as NSError).code)")
            }
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                hasUnlocked = true
                isUnlocked = true
            }
            removeShield(animated: true)
        }
    }

    func conceal(in scene: UIWindowScene?, appearance: UIUserInterfaceStyle) {
        guard hasUnlocked || UIApplication.shared.applicationState == .background else { return }
        isUnlocked = false
        shieldGeneration += 1
        if let shield {
            shield.layer.removeAllAnimations()
            shield.alpha = 1
            return
        }
        guard let scene else { return }
        let window = UIWindow(windowScene: scene)
        let controller = UIHostingController(rootView:
            ZStack {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                Image(systemName: "lock.fill").font(.system(size: 40)).foregroundStyle(.secondary)
            }.accessibilityHidden(true)
        )
        window.overrideUserInterfaceStyle = appearance
        window.windowLevel = .alert + 1
        window.rootViewController = controller
        window.isHidden = false
        shield = window
    }

    func interruptAuthentication() {
        context?.invalidate()
        context = nil
    }

    func lock() {
        ended = true
        interruptAuthentication()
        isUnlocked = false
        hasUnlocked = false
        removeShield(animated: false)
    }

    private func removeShield(animated: Bool) {
        guard let shield else { return }
        let generation = shieldGeneration
        if animated {
            UIView.animate(withDuration: 0.2, animations: { shield.alpha = 0 }) { [weak self] _ in
                guard let self, self.shieldGeneration == generation else { return }
                self.shield?.isHidden = true
                self.shield = nil
            }
        } else {
            shield.isHidden = true
            self.shield = nil
        }
    }
}

private struct PrivateBookAccessKey: EnvironmentKey {
    static let defaultValue: PrivateBookAccess? = nil
}

extension EnvironmentValues {
    var privateBookAccess: PrivateBookAccess? {
        get { self[PrivateBookAccessKey.self] }
        set { self[PrivateBookAccessKey.self] = newValue }
    }
}

private struct PrivateBookGate<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var access = PrivateBookAccess()
    @State private var isPresented = false
    let isShelf: Bool
    @ViewBuilder let content: (PrivateBookAccess) -> Content

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            if access.hasUnlocked {
                content(access)
                    .opacity(access.isUnlocked ? 1 : 0)
                    .accessibilityHidden(!access.isUnlocked)
            }
        }
        .environment(\.privateBookAccess, access)
        .onAppear {
            if isShelf { PrivateBookAccess.shelfSession = access }
            isPresented = true
            authenticate()
        }
        .onDisappear {
            isPresented = false
            // A pushed reader inherits this gate and keeps the session alive.
            if !isShelf || !access.hasUnlocked { access.lock() }
        }
        .onChange(of: phase) { phase in
            if phase == .active { authenticate() }
            else { conceal() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            authenticate()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            conceal()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            conceal()
            access.interruptAuthentication()
        }
    }

    private func conceal() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.windows.contains(where: \.isKeyWindow) }
        access.conceal(in: scene, appearance: colorScheme == .dark ? .dark : .light)
    }

    private func authenticate() {
        guard UIApplication.shared.applicationState == .active, isPresented || (isShelf && access.hasUnlocked) else { return }
        access.unlock {
            if isShelf && !access.isReading { dismiss() }
            else { NotificationCenter.default.post(name: PrivateBookAccess.exitReader, object: nil) }
        }
    }
}

struct PrivateReaderGate: ViewModifier {
    @Environment(\.privateBookAccess) private var inherited
    @EnvironmentObject private var library: BookLibraryModel
    let book: Book

    func body(content: Content) -> some View {
        if library.isPrivateBook(book) {
            if let inherited {
                content.modifier(UnlockedPrivateReader(access: inherited))
            } else {
                PrivateBookGate(isShelf: false) { _ in content }
                    .readingTabBarHidden()
            }
        } else {
            content
        }
    }
}

private struct UnlockedPrivateReader: ViewModifier {
    @ObservedObject var access: PrivateBookAccess

    func body(content: Content) -> some View {
        content
            .opacity(access.isUnlocked ? 1 : 0)
            .accessibilityHidden(!access.isUnlocked)
            .onAppear { access.isReading = true }
            .onDisappear { access.isReading = false }
    }
}

struct PrivateShelfAction: View {
    @EnvironmentObject private var library: BookLibraryModel
    let book: Book
    var onSuccess: () -> Void = {}

    var body: some View {
        Button(book.isPrivate ? "移出私密书架" : "移入私密书架",
               systemImage: book.isPrivate ? "lock.open" : "lock") {
            Task {
                guard await library.setPrivate(book, !book.isPrivate) else {
                    library.clearError()
                    Toast.reportFailure("私密书架更新失败", category: "私密书架",
                                        subject: Book.privateDisplayName, reason: "无法保存书架")
                    return
                }
                onSuccess()
                Toast.show(book.isPrivate ? "已移回书架" : "已移入私密书架", kind: .success)
            }
        }
    }
}
