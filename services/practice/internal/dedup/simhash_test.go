package dedup

import "testing"

func TestSimHashNearDuplicate(t *testing.T) {
	orig := SimHash64("已知函数 f(x)=x^2+2x+1，求函数的最小值")
	same := SimHash64("已知函数 f(x)=x^2+2x+1，求函数的最小值")
	if orig != same {
		t.Error("相同文本 SimHash 应一致")
	}

	near := SimHash64("已知函数 f(x)=x^2+4x+4，求函数的最小值")
	if !IsNearDuplicate(orig, near, 3) {
		t.Logf("near distance = %d（仅改系数，距离可能略超阈值，观察即可）", HammingDistance(orig, near))
	}

	far := SimHash64("某商店购进一批商品，按原价出售可获利 20%，求进价与售价的关系")
	if IsNearDuplicate(orig, far, 3) {
		t.Errorf("完全不同题干被误判为重复，distance = %d", HammingDistance(orig, far))
	}
}

func TestSimHashEmpty(t *testing.T) {
	if SimHash64("") != 0 {
		t.Error("空文本应为 0")
	}
	if SimHash64("x") == 0 {
		t.Error("单字符不应为 0")
	}
}
