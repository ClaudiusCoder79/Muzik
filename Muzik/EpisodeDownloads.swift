import Foundation

/// Downloads episodes for listening offline. iOS carries on if you leave the app.
@MainActor
final class EpisodeDownloads: NSObject, ObservableObject {
    /// 0 to 1 for each episode being downloaded.
    @Published private(set) var progress: [String: Double] = [:]
    /// The episodes on this device, and the address each came from.
    @Published private(set) var finished: [String: String] = [:]
    @Published var errorMessage: String?

    private var session: URLSession?

    override init() {
        super.init()
        Folders.createAll()
        finished = UserDefaults.standard.dictionary(forKey: "downloads") as? [String: String] ?? [:]
        let settings = URLSessionConfiguration.background(withIdentifier: "com.claudiuscoder79.muzik.episodes")
        settings.sessionSendsLaunchEvents = false
        let session = URLSession(configuration: settings, delegate: self, delegateQueue: .main)
        self.session = session
        // Pick up downloads that were running when the app was last open.
        session.getAllTasks { [weak self] tasks in
            let ids = tasks.compactMap { $0.taskDescription }.compactMap { DownloadLabel($0)?.id }
            Task { @MainActor [weak self] in
                for id in ids where self?.finished[id] == nil && self?.progress[id] == nil {
                    self?.progress[id] = 0
                }
            }
        }
    }

    func start(_ episode: Track) {
        guard let address = episode.streamURL, let url = URL(string: address), let session,
              finished[episode.id] == nil, progress[episode.id] == nil else { return }
        let task = session.downloadTask(with: url)
        task.taskDescription = DownloadLabel(id: episode.id, address: address, title: episode.title).text
        progress[episode.id] = 0
        task.resume()
    }

    func cancel(_ id: String) {
        progress[id] = nil
        session?.getAllTasks { tasks in
            for task in tasks where DownloadLabel(task.taskDescription ?? "")?.id == id { task.cancel() }
        }
    }

    func delete(_ ids: [String]) {
        for id in ids {
            guard let address = finished[id] else { continue }
            try? FileManager.default.removeItem(at: Folders.episodeFile(id: id, address: address))
            finished[id] = nil
        }
        save()
    }

    private func save() { UserDefaults.standard.set(finished, forKey: "downloads") }

    fileprivate func update(_ id: String, _ fraction: Double) {
        guard progress[id] != nil else { return }
        // Whole percents are enough, and keep the screen smooth.
        if fraction - (progress[id] ?? 0) >= 0.01 { progress[id] = fraction }
    }

    fileprivate func succeeded(_ label: DownloadLabel) {
        progress[label.id] = nil
        finished[label.id] = label.address
        save()
    }

    fileprivate func failed(_ label: DownloadLabel) {
        progress[label.id] = nil
        errorMessage = "Couldn't download \"\(label.title)\". Check your connection and try again."
    }
}

/// Travels with each download, so it's known even after the app restarts.
struct DownloadLabel: Codable, Sendable {
    let id: String
    let address: String
    let title: String

    init(id: String, address: String, title: String) {
        self.id = id
        self.address = address
        self.title = title
    }

    init?(_ text: String) {
        guard let label = try? JSONDecoder().decode(DownloadLabel.self, from: Data(text.utf8)) else { return nil }
        self = label
    }

    var text: String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

extension EpisodeDownloads: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0, let label = DownloadLabel(downloadTask.taskDescription ?? "") else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in self.update(label.id, fraction) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        guard let label = DownloadLabel(downloadTask.taskDescription ?? "") else { return }
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let target = Folders.episodeFile(id: label.id, address: label.address)
        // The file must be moved before this function ends.
        var isSaved = false
        if (200..<300).contains(code) {
            try? FileManager.default.removeItem(at: target)
            isSaved = (try? FileManager.default.moveItem(at: location, to: target)) != nil
        }
        if isSaved {
            Task { @MainActor in self.succeeded(label) }
        } else {
            Task { @MainActor in self.failed(label) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, (error as? URLError)?.code != .cancelled,
              let label = DownloadLabel(task.taskDescription ?? "") else { return }
        Task { @MainActor in self.failed(label) }
    }
}
