import Accelerate
import Foundation

/// The character-level Llama of makes-sense/keyboard-36kb, run on the CPU with Accelerate.
final class Model {
    static let context = 64

    private struct Config: Decodable {
        let hidden_size, head_dim, num_attention_heads, num_hidden_layers, intermediate_size, vocab_size: Int
        let rope_parameters: Rope
        let rms_norm_eps: Float
        struct Rope: Decodable { let rope_theta: Float }
    }

    private struct Layer {
        let inputNorm, postNorm, q, k, v, o, gate, up, down: [Float]
    }

    private let dim, headDim, heads, hidden, vocab: Int
    private let eps: Float
    private let embed, norm: [Float]
    private let layers: [Layer]
    private let cosines, sines: [Float]

    /// The keys and values of the symbols read so far. A value type: copying it forks the line.
    struct State {
        fileprivate(set) var ids: [Int] = []
        fileprivate var keys: [[Float]]
        fileprivate var values: [[Float]]
        fileprivate var logits: [Float] = []
    }

    init(directory: URL) throws {
        let config = try JSONDecoder().decode(
            Config.self, from: Data(contentsOf: directory.appendingPathComponent("config.json")))
        dim = config.hidden_size
        headDim = config.head_dim
        heads = config.num_attention_heads
        hidden = config.intermediate_size
        vocab = config.vocab_size
        eps = config.rms_norm_eps

        let file = try Data(contentsOf: directory.appendingPathComponent("model.safetensors"))
        let headerLength = file.prefix(8).reversed().reduce(0) { $0 << 8 | Int($1) }
        let body = 8 + headerLength
        guard file.count > body,
              let header = try JSONSerialization.jsonObject(with: file.subdata(in: 8..<body)) as? [String: Any]
        else { throw CocoaError(.fileReadCorruptFile) }

        func tensor(_ name: String) throws -> [Float] {
            guard let entry = header[name] as? [String: Any], entry["dtype"] as? String == "F32",
                  let range = entry["data_offsets"] as? [Int], body + range[1] <= file.count
            else { throw CocoaError(.fileReadCorruptFile) }
            var out = [Float](repeating: 0, count: (range[1] - range[0]) / 4)
            _ = out.withUnsafeMutableBytes { file.copyBytes(to: $0, from: (body + range[0])..<(body + range[1])) }
            return out
        }

        embed = try tensor("model.embed_tokens.weight")
        norm = try tensor("model.norm.weight")
        layers = try (0..<config.num_hidden_layers).map { i in
            let p = "model.layers.\(i)."
            return try Layer(
                inputNorm: tensor(p + "input_layernorm.weight"),
                postNorm: tensor(p + "post_attention_layernorm.weight"),
                q: tensor(p + "self_attn.q_proj.weight"), k: tensor(p + "self_attn.k_proj.weight"),
                v: tensor(p + "self_attn.v_proj.weight"), o: tensor(p + "self_attn.o_proj.weight"),
                gate: tensor(p + "mlp.gate_proj.weight"), up: tensor(p + "mlp.up_proj.weight"),
                down: tensor(p + "mlp.down_proj.weight"))
        }

        var cosines: [Float] = [], sines: [Float] = []
        for position in 0..<Model.context {
            for i in 0..<(config.head_dim / 2) {
                let angle = Float(position)
                    / powf(config.rope_parameters.rope_theta, Float(2 * i) / Float(config.head_dim))
                cosines.append(cosf(angle))
                sines.append(sinf(angle))
            }
        }
        self.cosines = cosines
        self.sines = sines
    }

    func start() -> State {
        let empty = [[Float]](repeating: [], count: layers.count)
        return State(keys: empty, values: empty)
    }

    /// The probabilities of the next symbol after `ids` (at most the last `context` of them).
    /// What `state` already read of them is not read again.
    func next(_ ids: [Int], _ state: inout State) -> [Float] {
        let ids = Array(ids.suffix(Model.context))
        var same = 0
        while same < min(ids.count, state.ids.count), ids[same] == state.ids[same] { same += 1 }
        if same == ids.count, same == state.ids.count { return state.logits }
        same = min(same, ids.count - 1)
        for l in layers.indices {
            state.keys[l].removeLast(state.keys[l].count - same * dim)
            state.values[l].removeLast(state.values[l].count - same * dim)
        }
        state.ids = Array(ids.prefix(same))
        var out: [Float] = []
        for id in ids[same...] { out = step(id, &state) }
        state.logits = softmax(out)
        return state.logits
    }

    func softmax(_ x: [Float]) -> [Float] {
        let top = vDSP.maximum(x)
        var e = vForce.exp(vDSP.add(-top, x))
        e = vDSP.divide(e, vDSP.sum(e))
        return e
    }

    private func multiply(_ matrix: [Float], _ x: [Float], rows: Int) -> [Float] {
        var y = [Float](repeating: 0, count: rows)
        cblas_sgemv(CblasRowMajor, CblasNoTrans, Int32(rows), Int32(x.count), 1, matrix, Int32(x.count), x, 1, 0, &y, 1)
        return y
    }

    private func normalized(_ x: [Float], _ weight: [Float]) -> [Float] {
        let scale = 1 / sqrtf(vDSP.meanSquare(x) + eps)
        return vDSP.multiply(scale, vDSP.multiply(x, weight))
    }

    private func rotate(_ x: inout [Float], position: Int) {
        let half = headDim / 2
        for head in 0..<heads {
            for i in 0..<half {
                let a = head * headDim + i, b = a + half
                let c = cosines[position * half + i], s = sines[position * half + i]
                (x[a], x[b]) = (x[a] * c - x[b] * s, x[b] * c + x[a] * s)
            }
        }
    }

    private func step(_ id: Int, _ state: inout State) -> [Float] {
        let position = state.ids.count
        var h = Array(embed[id * dim..<(id + 1) * dim])
        let scale = 1 / sqrtf(Float(headDim))
        for (l, layer) in layers.enumerated() {
            let x = normalized(h, layer.inputNorm)
            var q = multiply(layer.q, x, rows: dim)
            var k = multiply(layer.k, x, rows: dim)
            rotate(&q, position: position)
            rotate(&k, position: position)
            state.keys[l] += k
            state.values[l] += multiply(layer.v, x, rows: dim)

            var attended = [Float](repeating: 0, count: dim)
            q.withUnsafeBufferPointer { q in
                state.keys[l].withUnsafeBufferPointer { keys in
                    state.values[l].withUnsafeBufferPointer { values in
                        var scores = [Float](repeating: 0, count: position + 1)
                        for head in 0..<heads {
                            let at = head * headDim
                            for t in 0...position {
                                var dot: Float = 0
                                vDSP_dotpr(q.baseAddress! + at, 1, keys.baseAddress! + t * dim + at, 1, &dot,
                                           vDSP_Length(headDim))
                                scores[t] = dot * scale
                            }
                            let weights = softmax(scores)
                            for t in 0...position {
                                var w = weights[t]
                                attended.withUnsafeMutableBufferPointer { a in
                                    vDSP_vsma(values.baseAddress! + t * dim + at, 1, &w, a.baseAddress! + at, 1,
                                              a.baseAddress! + at, 1, vDSP_Length(headDim))
                                }
                            }
                        }
                    }
                }
            }
            h = vDSP.add(h, multiply(layer.o, attended, rows: dim))

            let y = normalized(h, layer.postNorm)
            var gate = multiply(layer.gate, y, rows: hidden)
            for i in gate.indices { gate[i] = gate[i] / (1 + expf(-gate[i])) }
            h = vDSP.add(h, multiply(layer.down, vDSP.multiply(gate, multiply(layer.up, y, rows: hidden)), rows: dim))
        }
        state.ids.append(id)
        return multiply(embed, normalized(h, norm), rows: vocab)
    }
}
