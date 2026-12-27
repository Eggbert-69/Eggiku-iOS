import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ContentRating: String, Sendable, Hashable, Codable, CaseIterable {
    case safe, suggestive, erotica, pornographic
}

public enum SeriesStatus: String, Sendable, Hashable, Codable {
    case ongoing, completed, hiatus, cancelled, unknown
}

public enum ReadingLayout: String, Sendable, Hashable, Codable {
    case rightToLeft, leftToRight, strip, unknown
}

public struct ResultPage<Item: Sendable>: Sendable {
    public var items: [Item]
    public var hasMore: Bool

    public init(items: [Item], hasMore: Bool) {
        self.items = items
        self.hasMore = hasMore
    }
}

public struct SearchQuery: Sendable, Hashable, Codable {
    public var text: String
    public var languages: [String]
    public var ratings: [ContentRating]

    public init(
        text: String = "",
        languages: [String] = ["en"],
        ratings: [ContentRating] = [.safe, .suggestive]
    ) {
        self.text = text
        self.languages = languages
        self.ratings = ratings
    }
}

public struct Series: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var sourceID: String
    public var title: String
    public var alternateTitles: [String]
    public var summary: String?
    public var authors: [String]
    public var artists: [String]
    public var tags: [String]
    public var status: SeriesStatus
    public var rating: ContentRating
    public var layout: ReadingLayout
    public var coverURL: URL?
    public var fullCoverURL: URL?
    public var webURL: URL?

    public init(
        id: String,
        sourceID: String,
        title: String,
        alternateTitles: [String] = [],
        summary: String? = nil,
        authors: [String] = [],
        artists: [String] = [],
        tags: [String] = [],
        status: SeriesStatus = .unknown,
        rating: ContentRating = .safe,
        layout: ReadingLayout = .unknown,
        coverURL: URL? = nil,
        fullCoverURL: URL? = nil,
        webURL: URL? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.title = title
        self.alternateTitles = alternateTitles
        self.summary = summary
        self.authors = authors
        self.artists = artists
        self.tags = tags
        self.status = status
        self.rating = rating
        self.layout = layout
        self.coverURL = coverURL
        self.fullCoverURL = fullCoverURL
        self.webURL = webURL
    }
}

public struct Chapter: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var seriesID: String
    public var number: String?
    public var volume: String?
    public var title: String?
    public var language: String
    public var groups: [String]
    public var publishedAt: Date?
    public var pageCount: Int
    public var externalURL: URL?
    public var webURL: URL?

    public init(
        id: String,
        seriesID: String,
        number: String? = nil,
        volume: String? = nil,
        title: String? = nil,
        language: String = "en",
        groups: [String] = [],
        publishedAt: Date? = nil,
        pageCount: Int = 0,
        externalURL: URL? = nil,
        webURL: URL? = nil
    ) {
        self.id = id
        self.seriesID = seriesID
        self.number = number
        self.volume = volume
        self.title = title
        self.language = language
        self.groups = groups
        self.publishedAt = publishedAt
        self.pageCount = pageCount
        self.externalURL = externalURL
        self.webURL = webURL
    }
}

public struct PageSet: Sendable {
    public var pages: [PageImage]
    public var fetchedAt: Date

    public init(
        pages: [PageImage],
        fetchedAt: Date
    ) {
        self.pages = pages
        self.fetchedAt = fetchedAt
    }
}

public struct PageImage: Sendable, Hashable {
    public var index: Int
    public var request: URLRequest
    public var smallRequest: URLRequest?

    public init(
        index: Int,
        request: URLRequest,
        smallRequest: URLRequest? = nil
    ) {
        self.index = index
        self.request = request
        self.smallRequest = smallRequest
    }
}

public struct ImageReport: Sendable {
    public var url: URL
    public var success: Bool
    public var cached: Bool
    public var bytes: Int
    public var milliseconds: Int

    public init(
        url: URL,
        success: Bool,
        cached: Bool,
        bytes: Int,
        milliseconds: Int
    ) {
        self.url = url
        self.success = success
        self.cached = cached
        self.bytes = bytes
        self.milliseconds = milliseconds
    }
}
