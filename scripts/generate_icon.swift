#!/usr/bin/env swift
// generate_icon.swift - Renders a crisp macOS AppIcon.icns programmatically at
// build time using CoreGraphics + ImageIO (zero binary assets in git, no iconutil quirks).
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import CoreGraphics
import Foundation
import ImageIO

guard CommandLine.arguments.count >= 2 else {
  fputs("Usage: generate_icon.swift <output.icns>\n", stderr)
  exit(1)
}

let outputICNS = CommandLine.arguments[1]
let outputURL = URL(fileURLWithPath: outputICNS)

guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
  fputs("Failed to create sRGB color space\n", stderr)
  exit(1)
}

func makeColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
  CGColor(colorSpace: colorSpace, components: [r, g, b, a])!
}

func renderPNG(pixelSize: Int) -> Data? {
  let s = CGFloat(pixelSize)
  guard
    let ctx = CGContext(
      data: nil,
      width: pixelSize,
      height: pixelSize,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )
  else { return nil }

  ctx.setAllowsAntialiasing(true)
  ctx.setShouldAntialias(true)
  ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

  // Outer macOS squircle background
  let inset = s * 0.08
  let bgRect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
  let bgPath = CGPath(roundedRect: bgRect, cornerWidth: s * 0.19, cornerHeight: s * 0.19, transform: nil)

  ctx.saveGState()
  ctx.addPath(bgPath)
  ctx.clip()

  let bgColors = [makeColor(0.12, 0.16, 0.22), makeColor(0.07, 0.10, 0.15)] as CFArray
  if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 1]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])
  }
  ctx.restoreGState()

  // Subtle rim highlight
  ctx.setStrokeColor(makeColor(1, 1, 1, 0.14))
  ctx.setLineWidth(max(1, s * 0.012))
  ctx.addPath(bgPath)
  ctx.strokePath()

  // Stylized e-reader body
  let readerW = s * 0.50
  let readerH = s * 0.64
  let readerRect = CGRect(x: (s - readerW) / 2, y: (s - readerH) / 2, width: readerW, height: readerH)
  let readerPath = CGPath(roundedRect: readerRect, cornerWidth: s * 0.055, cornerHeight: s * 0.055, transform: nil)
  ctx.setFillColor(makeColor(0.18, 0.21, 0.27))
  ctx.addPath(readerPath)
  ctx.fillPath()

  // E-ink paper screen inside bezel
  let padX = s * 0.045
  let padTop = s * 0.05
  let padBottom = s * 0.095
  let screenRect = CGRect(
    x: readerRect.minX + padX,
    y: readerRect.minY + padBottom,
    width: readerRect.width - 2 * padX,
    height: readerRect.height - padTop - padBottom
  )
  let screenPath = CGPath(roundedRect: screenRect, cornerWidth: s * 0.025, cornerHeight: s * 0.025, transform: nil)
  ctx.setFillColor(makeColor(0.94, 0.93, 0.90))
  ctx.addPath(screenPath)
  ctx.fillPath()

  // Filled storage bars (~80% full with safe ~80 MB top reserve)
  ctx.saveGState()
  ctx.addPath(screenPath)
  ctx.clip()

  let fillHeight = screenRect.height * 0.80
  let fillRect = CGRect(x: screenRect.minX, y: screenRect.minY, width: screenRect.width, height: fillHeight)
  let fillColors = [makeColor(0.00, 0.58, 0.56), makeColor(0.05, 0.42, 0.48)] as CFArray
  if let fGrad = CGGradient(colorsSpace: colorSpace, colors: fillColors, locations: [0, 1]) {
    ctx.drawLinearGradient(
      fGrad,
      start: CGPoint(x: fillRect.minX, y: fillRect.maxY),
      end: CGPoint(x: fillRect.minX, y: fillRect.minY),
      options: []
    )
  }

  // Horizontal chunk divider lines
  ctx.setStrokeColor(makeColor(1, 1, 1, 0.22))
  ctx.setLineWidth(max(1, s * 0.008))
  for i in 1...4 {
    let y = screenRect.minY + (fillHeight * CGFloat(i) / 5.0)
    ctx.move(to: CGPoint(x: screenRect.minX, y: y))
    ctx.addLine(to: CGPoint(x: screenRect.maxX, y: y))
  }
  ctx.strokePath()

  // Checkmark badge in center of fill
  let badgeRadius = s * 0.09
  let badgeCenter = CGPoint(x: screenRect.midX, y: screenRect.minY + fillHeight * 0.52)
  ctx.setFillColor(makeColor(1, 1, 1, 0.94))
  ctx.fillEllipse(
    in: CGRect(
      x: badgeCenter.x - badgeRadius,
      y: badgeCenter.y - badgeRadius,
      width: badgeRadius * 2,
      height: badgeRadius * 2
    ))

  ctx.setStrokeColor(makeColor(0.02, 0.46, 0.47))
  ctx.setLineWidth(max(1.5, s * 0.024))
  ctx.setLineCap(.round)
  ctx.setLineJoin(.round)
  ctx.move(to: CGPoint(x: badgeCenter.x - badgeRadius * 0.42, y: badgeCenter.y))
  ctx.addLine(to: CGPoint(x: badgeCenter.x - badgeRadius * 0.10, y: badgeCenter.y - badgeRadius * 0.34))
  ctx.addLine(to: CGPoint(x: badgeCenter.x + badgeRadius * 0.44, y: badgeCenter.y + badgeRadius * 0.32))
  ctx.strokePath()

  ctx.restoreGState()

  // Chin dot on e-reader bezel
  let dotR = s * 0.015
  ctx.setFillColor(makeColor(0.65, 0.70, 0.78, 0.65))
  ctx.fillEllipse(
    in: CGRect(
      x: readerRect.midX - dotR,
      y: readerRect.minY + padBottom * 0.45 - dotR,
      width: dotR * 2,
      height: dotR * 2
    ))

  guard let cgImage = ctx.makeImage() else { return nil }
  let mutableData = NSMutableData()
  guard let dest = CGImageDestinationCreateWithData(mutableData, "public.png" as CFString, 1, nil) else {
    return nil
  }
  CGImageDestinationAddImage(dest, cgImage, nil)
  guard CGImageDestinationFinalize(dest) else { return nil }
  return mutableData as Data
}

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
  var be = value.bigEndian
  withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// Standard macOS ICNS PNG-backed icon types
let entries: [(String, Int)] = [
  ("icp4", 16),  // 16x16
  ("icp5", 32),  // 32x32
  ("icp6", 64),  // 64x64
  ("ic07", 128),  // 128x128
  ("ic08", 256),  // 256x256
  ("ic09", 512),  // 512x512
  ("ic10", 1024),  // 512x512@2x
  ("ic11", 32),  // 16x16@2x
  ("ic12", 64),  // 32x32@2x
  ("ic13", 256),  // 128x128@2x
  ("ic14", 512),  // 256x256@2x
]

var pngCache: [Int: Data] = [:]
var body = Data()

for (tag, px) in entries {
  let png: Data
  if let cached = pngCache[px] {
    png = cached
  } else {
    guard let rendered = renderPNG(pixelSize: px) else {
      fputs("Failed to render \(px)x\(px)\n", stderr)
      exit(1)
    }
    pngCache[px] = rendered
    png = rendered
  }
  body.append(contentsOf: tag.utf8)
  appendUInt32BE(&body, UInt32(8 + png.count))
  body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
appendUInt32BE(&icns, UInt32(8 + body.count))
icns.append(body)

try icns.write(to: outputURL)
