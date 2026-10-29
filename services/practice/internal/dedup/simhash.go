// Package dedup 变式题去重（§9.3 第④层）：SimHash 近似文本去重。
// embedding 语义去重（pgvector 余弦最近邻）在 pipeline.semanticDedup 中实现，
// 本包只承担 SimHash 前置过滤。
package dedup

import (
	"hash/fnv"
	"math/bits"
	"unicode/utf8"
)

// SimHash64 计算文本的 64 位 SimHash。
// 特征：字符 bigram（对中文题干有效，无需分词）。
func SimHash64(text string) uint64 {
	var v [64]int32
	runes := []rune(text)

	add := func(h uint64) {
		for i := 0; i < 64; i++ {
			if h&(1<<uint(i)) != 0 {
				v[i]++
			} else {
				v[i]--
			}
		}
	}

	if len(runes) == 0 {
		return 0
	}
	if len(runes) == 1 {
		add(hash64(string(runes[0])))
	} else {
		for i := 0; i+1 < len(runes); i++ {
			add(hash64(string(runes[i : i+2])))
		}
	}

	var out uint64
	for i := 0; i < 64; i++ {
		if v[i] > 0 {
			out |= 1 << uint(i)
		}
	}
	return out
}

// HammingDistance 两个 SimHash 的海明距离。
func HammingDistance(a, b uint64) int {
	return bits.OnesCount64(a ^ b)
}

// IsNearDuplicate 近似重复判定：距离 ≤ threshold（经验值 3，题干长度短时更敏感）。
// 「与原题过于雷同」和「两个变式互相雷同」都用它拦截。
func IsNearDuplicate(a, b uint64, threshold int) bool {
	return HammingDistance(a, b) <= threshold
}

func hash64(s string) uint64 {
	h := fnv.New64a()
	buf := make([]byte, 0, utf8.UTFMax*len(s))
	buf = append(buf, s...)
	_, _ = h.Write(buf)
	return h.Sum64()
}
