import SwiftUI

enum OfflineCategoryOption: String, CaseIterable, Identifiable {
    case movie
    case comic
    case gallery
    case creator
    case collection

    var id: String { rawValue }

    var title: String {
        switch self {
        case .movie: return "影视"
        case .comic: return "漫画"
        case .gallery: return "写真图集"
        case .creator: return "创作者"
        case .collection: return "专题合集"
        }
    }

    var symbol: String {
        switch self {
        case .movie: return "film.fill"
        case .comic: return "book.closed.fill"
        case .gallery: return "photo.on.rectangle.angled"
        case .creator: return "person.2.fill"
        case .collection: return "square.stack.3d.up.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .movie: return "自动落入 _movie 并按影视番号清洗"
        case .comic: return "自动落入 _comic 并整理漫画压缩包"
        case .gallery: return "自动落入 _gallery 并整理写真图集"
        case .creator: return "自动落入创作者待整理目录"
        case .collection: return "自动落入合集待整理目录"
        }
    }
}

struct OfflineCategoryPickerSheet: View {
    let title: String
    let count: Int
    let onSelect: (OfflineCategoryOption) -> Void

    @Environment(\.dismiss) private var dismiss

    init(
        title: String,
        count: Int = 1,
        onSelect: @escaping (OfflineCategoryOption) -> Void
    ) {
        self.title = title
        self.count = count
        self.onSelect = onSelect
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(count == 1 ? "选择下载分类" : "为 " + count.description + " 个任务选择分类")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    VStack(spacing: 10) {
                        ForEach(OfflineCategoryOption.allCases) { option in
                            Button {
                                onSelect(option)
                                dismiss()
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: option.symbol)
                                        .font(.title3.weight(.semibold))
                                        .frame(width: 34, height: 34)
                                        .foregroundStyle(.tint)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(option.title)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(option.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .pmlGlassCard(cornerRadius: 18)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(20)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
