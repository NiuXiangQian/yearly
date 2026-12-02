import SwiftUI
import UniformTypeIdentifiers

struct NativeMediaDetailsPanel: View {
    let item: NativeTimelineItem
    let visible: Bool
    let edit: (() -> Void)?
    let showMap: (NativeCaptureLocation) -> Void

    private let card = Color(uiColor: .secondarySystemBackground)
    private var settings: NativeCaptureSettings? { item.metadata?.raw_metadata }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let remark = item.remark, !remark.isEmpty {
                Text(remark)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16).background(card, in: RoundedRectangle(cornerRadius: 18))
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        if item.time_unknown != true, let date = NativeLocalDateTime.date(item.corrected_taken_at_local ?? item.taken_at_local) {
                            Text(date.formatted(Date.FormatStyle(date: .complete, time: .shortened,
                                locale: Locale(identifier: "zh_CN"), timeZone: NativeLocalDateTime.zone)))
                                .font(.headline)
                        } else {
                            Text("拍摄时间未知").font(.headline)
                            if item.day != "日期未知" { Text("归档日期 · " + item.day).font(.subheadline) }
                        }
                        if let file = item.primary {
                            Text(file.original_filename).font(.subheadline).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    Spacer(minLength: 0)
                    if let edit {
                        Button("编辑", action: edit)
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityLabel("编辑影像信息")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)

                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { device; Spacer(minLength: 4); fileFormat }
                        VStack(alignment: .leading, spacing: 6) { device; fileFormat }
                    }
                    if let lens = settings?.lens, !lens.isEmpty {
                        Text(lens).foregroundStyle(.secondary)
                    }
                    if let style = settings?.photographicStyle {
                        LabeledContent("摄影风格", value: style).foregroundStyle(.secondary)
                    }
                    let facts = fileFacts
                    if !facts.isEmpty { Text(facts).foregroundStyle(.secondary) }
                }
                .font(.subheadline)
                .padding(16)

                let values = exposureValues
                if !values.isEmpty {
                    Divider()
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            ForEach(values, id: \.name) { value in
                                if value.name != values.first?.name { Divider().frame(height: 14) }
                                Text(value.text).fixedSize()
                                    .frame(maxWidth: .infinity)
                                    .accessibilityLabel(value.name + " " + value.text)
                            }
                        }
                        VStack(spacing: 6) {
                            ForEach(values, id: \.name) { value in
                                LabeledContent(value.name, value: value.text)
                            }
                        }
                    }
                    .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 12)
                }
            }
            .background(card, in: RoundedRectangle(cornerRadius: 18))

            if let location = NativeCaptureLocation(item) {
                Button { showMap(location) } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.overlay {
                            if visible { NativeCaptureMapPreview(location: location) }
                        }
                            .frame(height: 136).allowsHitTesting(false).accessibilityHidden(true)
                        HStack {
                            Label(location.name ?? "查看拍摄位置", systemImage: "mappin.and.ellipse")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 16).frame(minHeight: 48)
                    }
                    .background(card).clipShape(RoundedRectangle(cornerRadius: 18))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(["查看拍摄位置", location.name].compactMap { $0 }.joined(separator: "，"))
            } else if let place = item.location_name, !place.isEmpty {
                Label(place, systemImage: "mappin.and.ellipse").font(.subheadline)
                    .padding(.horizontal, 4)
            }
            if let tags = item.tags, !tags.isEmpty {
                Label(tags.joined(separator: "、"), systemImage: "tag")
                    .font(.subheadline).foregroundStyle(.secondary).padding(4)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: 600)
        .foregroundStyle(.primary)
        .environment(\.colorScheme, .dark)
    }

    private var device: some View {
        let camera = [item.device_make, item.device_model].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let type = item.media_type == "video" ? "视频" : item.media_type == "live_photo" ? "实况照片" : "照片"
        return Text(camera.isEmpty ? type : camera).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var fileFormat: some View {
        if let file = item.primary {
            let ext = (file.original_filename as NSString).pathExtension
            let format = ext.isEmpty ? UTType(mimeType: file.mime_type)?.preferredFilenameExtension ?? "" : ext
            HStack(spacing: 6) {
                if !format.isEmpty {
                    Text(format.uppercased()).font(.caption.weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                }
                if item.media_type == "live_photo" {
                    Image(systemName: "livephoto").accessibilityLabel("实况照片")
                }
            }
        }
    }

    private var fileFacts: String {
        var parts: [String] = []
        if let w = item.width, let h = item.height, w > 0, h > 0 {
            let rotated = settings?.swapsPixelAxes == true
            let pixels = Double(w) * Double(h) / 1_000_000
            if item.media_type != "video", pixels >= 1 {
                parts.append(pixels.formatted(.number.precision(.fractionLength(0...1))) + " MP")
            }
            parts.append("\(rotated ? h : w) × \(rotated ? w : h)")
        }
        if let duration = item.videoDuration {
            parts.append(duration)
        }
        if let file = item.primary {
            parts.append(ByteCountFormatter.string(fromByteCount: file.file_size, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    private var exposureValues: [(name: String, text: String)] {
        guard let settings else { return [] }
        func format(_ number: Double) -> String {
            number.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
        }
        var values: [(String, String)] = []
        if let iso = settings.iso, iso > 0 { values.append(("感光度", "ISO " + format(iso))) }
        if let focal = settings.equivalentFocalLength, focal > 0 {
            values.append(("等效焦距", format(focal) + " mm"))
        } else if let focal = settings.focalLength, focal > 0 {
            values.append(("焦距", format(focal) + " mm"))
        }
        if let ev = settings.exposureBias { values.append(("曝光补偿", (ev > 0 ? "+" : "") + format(ev) + " EV")) }
        if let f = settings.aperture, f > 0 { values.append(("光圈", "ƒ" + format(f))) }
        if let time = settings.exposureTime, time > 0 {
            let reciprocal = 1 / time
            let shutter = time < 1 && abs(reciprocal - reciprocal.rounded()) < 0.05 * reciprocal
                ? "1/" + format(reciprocal.rounded()) : format(time)
            values.append(("快门", shutter + " s"))
        }
        return values
    }
}
