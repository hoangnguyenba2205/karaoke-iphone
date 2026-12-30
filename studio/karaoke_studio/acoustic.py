"""Mô hình âm học wav2vec 2.0 (bản large, chuẩn hoá trước) viết gọn bằng PyTorch.

Tên các lớp trùng với file trọng số của nguyenvulebinh/lyric-alignment nên nạp thẳng được,
và app không phải mang theo cả thư viện transformers.
"""
from __future__ import annotations

import json

import torch
from torch import nn
from torch.nn import functional as F

from . import models


class _ConvLayer(nn.Module):
    def __init__(self, inputs: int, outputs: int, kernel: int, stride: int, bias: bool) -> None:
        super().__init__()
        self.conv = nn.Conv1d(inputs, outputs, kernel, stride, bias=bias)
        self.layer_norm = nn.LayerNorm(outputs)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return F.gelu(self.layer_norm(self.conv(x).transpose(1, 2)).transpose(1, 2))


class _Attention(nn.Module):
    def __init__(self, size: int, heads: int) -> None:
        super().__init__()
        self.heads = heads
        self.k_proj, self.v_proj, self.q_proj, self.out_proj = (nn.Linear(size, size) for _ in range(4))

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        batch, length, size = x.shape
        q, k, v = (
            layer(x).view(batch, length, self.heads, -1).transpose(1, 2)
            for layer in (self.q_proj, self.k_proj, self.v_proj)
        )
        return self.out_proj(F.scaled_dot_product_attention(q, k, v).transpose(1, 2).reshape(batch, length, size))


class _FeedForward(nn.Module):
    def __init__(self, size: int, inner: int) -> None:
        super().__init__()
        self.intermediate_dense, self.output_dense = nn.Linear(size, inner), nn.Linear(inner, size)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.output_dense(F.gelu(self.intermediate_dense(x)))


class _EncoderLayer(nn.Module):
    def __init__(self, config: dict) -> None:
        super().__init__()
        size = config["hidden_size"]
        self.attention = _Attention(size, config["num_attention_heads"])
        self.layer_norm = nn.LayerNorm(size)
        self.feed_forward = _FeedForward(size, config["intermediate_size"])
        self.final_layer_norm = nn.LayerNorm(size)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        x = x + self.attention(self.layer_norm(x))
        return x + self.feed_forward(self.final_layer_norm(x))


class LyricModel(nn.Module):
    def __init__(self, config: dict) -> None:
        super().__init__()
        size, channels = config["hidden_size"], config["conv_dim"]
        shapes = zip([1, *channels[:-1]], channels, config["conv_kernel"], config["conv_stride"])
        self.convs = nn.ModuleList(_ConvLayer(*shape, bias=config["conv_bias"]) for shape in shapes)
        self.projection_norm = nn.LayerNorm(channels[-1])
        self.projection = nn.Linear(channels[-1], size)
        kernel = config["num_conv_pos_embeddings"]
        self.position = nn.Conv1d(size, size, kernel, padding=kernel // 2, groups=config["num_conv_pos_embedding_groups"])
        self.layers = nn.ModuleList(_EncoderLayer(config) for _ in range(config["num_hidden_layers"]))
        self.encoder_norm = nn.LayerNorm(size)
        # Ba lớp riêng của mô hình này; bỏ qua chúng thì kết quả vô nghĩa.
        self.feature_transform = nn.Sequential()
        for i in (1, 2, 3):
            self.feature_transform.add_module(f"linear{i}", nn.Linear(size, size))
            self.feature_transform.add_module(f"bn{i}", nn.BatchNorm1d(size))
            self.feature_transform.add_module(f"activation{i}", nn.LeakyReLU())
        self.lm_head = nn.Linear(size, config["vocab_size"])

    def forward(self, audio: torch.Tensor) -> torch.Tensor:
        """audio: (1, mẫu) ở 16 kHz. Trả về (khung, ký tự)."""
        x = audio[:, None]
        for conv in self.convs:
            x = conv(x)
        x = self.projection(self.projection_norm(x.transpose(1, 2)))
        x = x + F.gelu(self.position(x.transpose(1, 2))[..., : x.shape[1]]).transpose(1, 2)
        for layer in self.layers:
            x = layer(x)
        return self.lm_head(self.feature_transform(self.encoder_norm(x)[0]))


_PREFIXES = {
    "wav2vec2.feature_extractor.conv_layers.": "convs.",
    "wav2vec2.feature_projection.layer_norm.": "projection_norm.",
    "wav2vec2.feature_projection.projection.": "projection.",
    "wav2vec2.encoder.pos_conv_embed.conv.": "position.",
    "wav2vec2.encoder.layers.": "layers.",
    "wav2vec2.encoder.layer_norm.": "encoder_norm.",
}


def load() -> tuple[LyricModel, dict[str, int]]:
    config = json.loads(models.path(models.LYRICS, "config.json").read_text(encoding="utf-8"))
    vocab = json.loads(models.path(models.LYRICS, "vocab.json").read_text(encoding="utf-8"))
    raw = torch.load(models.path(models.LYRICS, "pytorch_model.bin"), map_location="cpu", weights_only=True, mmap=True)
    weights = {}
    for name, value in raw.items():
        for old, new in _PREFIXES.items():
            if name.startswith(old):
                name = new + name[len(old):]
                break
        weights[name] = value
    # Trọng số lớp vị trí được lưu tách thành độ lớn và hướng.
    scale, direction = weights.pop("position.weight_g"), weights.pop("position.weight_v")
    weights["position.weight"] = scale * direction / direction.norm(dim=(0, 1), keepdim=True)
    weights.pop("wav2vec2.masked_spec_embed", None)  # chỉ dùng khi huấn luyện
    with torch.device("meta"):
        model = LyricModel(config)
    model.load_state_dict(weights, assign=True)
    return model.float().eval(), vocab
