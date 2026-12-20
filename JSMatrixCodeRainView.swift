//
//  JSMatrixCodeRainView.swift
//  matrixCodeRain
//
//  Created by Shuo Zhang on 2016/9/30.
//  Copyright © 2016年 Jon Showing. All rights reserved.
//

import UIKit

final class JSMatrixCodeRainView: UIView {

    // MARK: - Configurable Properties

    @IBInspectable var dropInterval: Double = 0.15 {
        didSet { dropInterval = max(0.016, dropInterval) }
    }
    @IBInspectable var newTrackInterval: Double = 0.4 {
        didSet { newTrackInterval = max(0.05, newTrackInterval) }
    }
    @IBInspectable var trackSpacing: Int = 5
    @IBInspectable var fontSize: CGFloat = 17 {
        didSet { setupFontAndMetrics() }
    }

    // MARK: - Internal Models

    private struct Track {
        let column: Int
        let totalLength: Int
        let glowLength: Int
        let fadeLength: Int
        var headRow: Int = 0

        var tailRow: Int {
            max(0, headRow - totalLength)
        }

        func brightness(at row: Int) -> CGFloat {
            let distanceFromHead = headRow - row - 1
            let raw = max(0, 1.0 - CGFloat(distanceFromHead) / CGFloat(totalLength))
            if distanceFromHead < glowLength {
                return min(1.0, raw * 1.2)
            } else if distanceFromHead > totalLength - fadeLength {
                return raw * 0.4
            }
            return raw
        }
    }

    // MARK: - Constants & Caches

    private static let characters: [String] = Array(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    ).map { String($0) }

    private static let brightnessSteps = 12
    private static let maxGlowLength = 3
    private static let minTrackLength = 8
    private static let characterChangeRate = 0.9
    private static let characterChangeInterval: TimeInterval = 0.05

    private var font: UIFont = .monospacedSystemFont(ofSize: 17, weight: .regular)
    private var characterSize: CGSize = .zero
    private var columnWidth: CGFloat = 0
    private var columnCount: Int = 0
    private var rowCount: Int = 0

    /// 预缓存不同亮度档位的文本属性，避免每帧重复创建 UIColor / NSShadow
    private var attributesCache: [[NSAttributedString.Key: Any]] = []

    // MARK: - State

    private var grid: [[String]] = []
    private var tracks: [Track] = []

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var dropAccumulator: TimeInterval = 0
    private var spawnAccumulator: TimeInterval = 0
    private var flickerAccumulator: TimeInterval = 0
    private var hasStartedSpawning = false

    // MARK: - Lifecycle

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    deinit {
        stopAnimation()
    }

    private func commonInit() {
        backgroundColor = .black
        isOpaque = true
        setupFontAndMetrics()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        rebuildGridIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            startAnimation()
        } else {
            stopAnimation()
        }
    }

    // MARK: - Setup & Caching

    private func setupFontAndMetrics() {
        font = UIFont(name: "Matrix Code NFI", size: fontSize)
            ?? UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)

        attributesCache = (0...Self.brightnessSteps).map { step in
            let brightness = CGFloat(step) / CGFloat(Self.brightnessSteps)
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 2.0
            shadow.shadowColor = UIColor(white: 1.0, alpha: brightness)
            shadow.shadowOffset = .zero

            return [
                .foregroundColor: UIColor(
                    hue: 127.0 / 360.0,
                    saturation: 0.97,
                    brightness: brightness,
                    alpha: 1.0
                ),
                .font: font,
                .shadow: shadow
            ]
        }

        let sampleSize = ("T" as NSString).size(withAttributes: [.font: font])
        characterSize = CGSize(width: ceil(sampleSize.width), height: ceil(sampleSize.height))
        columnWidth = characterSize.width + 2.0
        rebuildGridIfNeeded()
    }

    private func rebuildGridIfNeeded() {
        guard bounds.width > 0, bounds.height > 0, columnWidth > 0, characterSize.height > 0 else {
            return
        }

        let newColumns = Int(ceil(bounds.width / columnWidth))
        let newRows = Int(ceil(bounds.height / characterSize.height))
        guard newColumns != columnCount || newRows != rowCount else { return }

        columnCount = newColumns
        rowCount = newRows
        grid = (0..<columnCount).map { _ in
            (0..<rowCount).map { _ in Self.randomCharacter() }
        }
        tracks.removeAll()
        hasStartedSpawning = false
        spawnAccumulator = 0
        if displayLink != nil {
            spawnTrack(at: columnCount / 2)
            setNeedsDisplay()
        }
    }

    private static func randomCharacter() -> String {
        characters.randomElement() ?? "0"
    }

    // MARK: - Animation Loop

    private func startAnimation() {
        guard displayLink == nil else { return }
        lastTimestamp = 0
        dropAccumulator = 0
        spawnAccumulator = 0
        flickerAccumulator = 0

        if tracks.isEmpty && columnCount > 0 {
            spawnTrack(at: columnCount / 2)
        }

        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard columnCount > 0, rowCount > 0 else { return }

        if lastTimestamp == 0 {
            lastTimestamp = link.timestamp
            return
        }

        // 防止切后台返回后 dt 过大导致跳帧异常
        let dt = min(link.timestamp - lastTimestamp, 0.1)
        lastTimestamp = link.timestamp

        var needsRedraw = false

        // 1. 字符随机闪烁
        flickerAccumulator += dt
        if flickerAccumulator >= Self.characterChangeInterval {
            flickerAccumulator = 0
            flickerCharacters()
            needsRedraw = true
        }

        // 2. 轨迹下落与回收
        dropAccumulator += dt
        if dropAccumulator >= dropInterval {
            dropAccumulator -= dropInterval
            advanceTracks()
            needsRedraw = true
        }

        // 3. 生成新轨迹
        spawnAccumulator += dt
        let spawnThreshold = hasStartedSpawning ? newTrackInterval : 2.0
        if spawnAccumulator >= spawnThreshold {
            spawnAccumulator = 0
            hasStartedSpawning = true
            if let column = availableColumns().randomElement() {
                spawnTrack(at: column)
                needsRedraw = true
            }
        }

        if needsRedraw {
            setNeedsDisplay()
        }
    }

    // MARK: - State Updates

    private func flickerCharacters() {
        for col in 0..<columnCount {
            if Double.random(in: 0..<1) < Self.characterChangeRate {
                let row = Int.random(in: 0..<rowCount)
                grid[col][row] = Self.randomCharacter()
            }
        }
    }

    private func advanceTracks() {
        for index in tracks.indices {
            tracks[index].headRow += 1
        }
        // 自动回收已完全离开屏幕的轨迹
        tracks.removeAll { $0.tailRow >= rowCount }
    }

    private func availableColumns() -> [Int] {
        var blocked = Set<Int>()
        for track in tracks where track.tailRow <= trackSpacing {
            blocked.insert(track.column)
        }
        return (0..<columnCount).filter { !blocked.contains($0) }
    }

    private func spawnTrack(at column: Int) {
        let maxLength = max(Self.minTrackLength, rowCount)
        let length = Int.random(in: Self.minTrackLength...maxLength)
        let glowLength = Int.random(in: 0...min(Self.maxGlowLength, length))
        let fadeRange = max(0, length - glowLength)
        let fadeLength = fadeRange > 0 ? Int.random(in: 0..<fadeRange) : 0

        tracks.append(Track(
            column: column,
            totalLength: length,
            glowLength: glowLength,
            fadeLength: fadeLength
        ))
    }

    // MARK: - Rendering

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }

        context.setFillColor(UIColor.black.cgColor)
        context.fill(rect)

        for track in tracks {
            guard track.column < columnCount else { continue }
            let colChars = grid[track.column]
            let startRow = max(0, track.tailRow)
            let endRow = min(track.headRow, rowCount)
            guard startRow < endRow else { continue }

            let x = CGFloat(track.column) * columnWidth
            for row in startRow..<endRow {
                let y = CGFloat(row) * characterSize.height
                let brightness = track.brightness(at: row)
                let cacheIndex = min(
                    Self.brightnessSteps,
                    max(0, Int(round(brightness * CGFloat(Self.brightnessSteps))))
                )
                let drawRect = CGRect(x: x, y: y, width: characterSize.width, height: characterSize.height)
                (colChars[row] as NSString).draw(in: drawRect, withAttributes: attributesCache[cacheIndex])
            }
        }
    }
}

