package clients

// parseKpIDs 单元测试：模型返回常被代码块 / 杂文本包裹，解析须容忍。

import (
	"reflect"
	"testing"
)

func TestParseKpIDs(t *testing.T) {
	cases := []struct {
		name    string
		content string
		want    []int64
		wantErr bool
	}{
		{"纯 JSON", `{"kp_ids":[1,2]}`, []int64{1, 2}, false},
		{"代码块包裹", "```json\n{\"kp_ids\":[3, 5]}\n```", []int64{3, 5}, false},
		{"杂文本前后包裹", "推荐知识点如下：{\"kp_ids\":[7]} 以上供参考", []int64{7}, false},
		{"空列表", `{"kp_ids":[]}`, []int64{}, false},
		{"缺 kp_ids 字段", `{"other":1}`, nil, false},
		{"无 JSON 对象", "无法判断", nil, true},
		{"JSON 损坏", `{"kp_ids":[1,`, nil, true},
		{"空串", "", nil, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, err := parseKpIDs(c.content)
			if c.wantErr {
				if err == nil {
					t.Fatalf("期望报错, got %v", got)
				}
				return
			}
			if err != nil {
				t.Fatalf("解析失败: %v", err)
			}
			if !reflect.DeepEqual(got, c.want) {
				t.Fatalf("got %v, want %v", got, c.want)
			}
		})
	}
}
