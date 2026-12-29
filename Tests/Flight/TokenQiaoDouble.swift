import Foundation

/// No request and no speech files. The page and its settings are the real ones.
enum TokenQiaoProbe {
    enum Outcome { case hit(seconds: Double), turned(pixels: Bool, seconds: Double), missed(String), failed(String) }
    static func run(_ access: TokenQiao.Access) async -> Outcome { .hit(seconds: 1.2) }
}
enum TokenQiaoSpeech { static func prepare() async -> String? { nil } }
