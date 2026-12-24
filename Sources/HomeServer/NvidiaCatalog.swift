import Foundation

/// NVIDIA's model list mixes chat models with others and has no field to tell them apart. These are the chat models
/// under "LLM APIs" at https://docs.api.nvidia.com/nim/reference/llm-apis on 24 December 2026, without its safety
/// classifiers and translators. They are only shown first. Every listed model stays available, and being documented
/// doesn't mean an account can use it.
enum NvidiaCatalog {
    static func covers(_ address: URL) -> Bool { address.host?.lowercased() == "integrate.api.nvidia.com" }

    static let chatModels: Set<String> = [
        "deepseek-ai/deepseek-v4-flash", "deepseek-ai/deepseek-v4-flash-0731", "deepseek-ai/deepseek-v4-pro",
        "google/codegemma-7b", "google/gemma-7b",
        "meta/llama2-70b", "meta/llama-3.1-8b-instruct", "meta/llama-3.1-70b-instruct", "meta/llama-3.2-1b-instruct",
        "meta/llama-3.2-3b-instruct", "meta/llama-3.3-70b-instruct",
        "microsoft/phi-4-mini-instruct", "microsoft/phi-4-mini-flash-reasoning",
        "minimaxai/minimax-m2.5", "minimaxai/minimax-m2.7",
        "mistralai/mistral-nemotron", "mistralai/mixtral-8x7b-instruct", "mistralai/mixtral-8x22b-instruct",
        "moonshotai/kimi-k2-instruct", "moonshotai/kimi-k2-thinking", "moonshotai/kimi-k3",
        "nvidia/llama-3.3-nemotron-super-49b-v1", "nvidia/llama-3.3-nemotron-super-49b-v1.5",
        "nvidia/llama-3.1-nemotron-ultra-253b-v1", "nvidia/nemotron-3-ultra-550b-a55b",
        "nvidia/nemotron-3.5-lightning-30b-a3b", "nvidia/nemotron-3.5-bolt-e4b", "nvidia/nemotron-3-nano-30b-a3b",
        "nvidia/nemotron-3-super-120b-a12b", "nvidia/nvidia-nemotron-nano-9b-v2", "nvidia/usdcode",
        "openai/gpt-oss-20b", "openai/gpt-oss-120b", "poolside/laguna-xs-2-1",
        "qwen/qwen2.5-coder-32b-instruct", "qwen/qwen3-next-80b-a3b-instruct", "qwen/qwen3-next-80b-a3b-thinking",
        "qwen/qwq-32b", "sarvamai/sarvam-m", "stepfun-ai/step-3.5-flash", "stockmark/stockmark-2-100b-instruct",
        "upstage/solar-10.7b-instruct",
        "z-ai/glm4.7", "z-ai/glm5.1", "z-ai/glm-5.2", "z-ai/glm-5.3", "z-ai/glm-5.3-flash"
    ]
}
