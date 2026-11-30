package bb_ability_file_test

import (
	"strings"
	"testing"
)

// *.input.validate 经同一 APIExecuter 解析 bbfile 引用：本人文件通过，他人文件与不合格式同返回 10003。
func TestInputValidateResolvesOwnedRefs(t *testing.T) {
	db, _ := setup(t)
	alice := login(t, db, "alice", "alice@example.com", "111111")
	bob := login(t, db, "bob", "bob@example.com", "222222")
	_, pdb := call(t, alice, "file.upload", map[string]interface{}{"name": "target.pdb", "content": b64(tinyPDB)})
	_, sdf := call(t, alice, "file.upload", map[string]interface{}{"name": "lig.sdf", "content": b64("lig\n  test\n\n  0  0  0  0  0  0            999 V2000\nM  END\n$$$$\n")})
	pdbRef, sdfRef := pdb["ref"].(string), sdf["ref"].(string)
	design := func(ref string) map[string]interface{} {
		return map[string]interface{}{"input_data": map[string]interface{}{"binder_length": 60, "target": map[string]interface{}{
			"file": ref, "chains": map[string]interface{}{"A": map[string]interface{}{"crop": []interface{}{"1-1"}, "hotspots": []interface{}{1}}},
		}}}
	}
	predict := func(ref string) map[string]interface{} {
		return map[string]interface{}{"input_data": map[string]interface{}{"name": "lig", "sequences": []interface{}{
			map[string]interface{}{"proteinChain": map[string]interface{}{"sequence": "AAAAAAAAAA", "count": 1}},
			map[string]interface{}{"ligand": map[string]interface{}{"ligand": "FILE_" + ref, "count": 1}},
			map[string]interface{}{"ion": map[string]interface{}{"ion": "MG", "count": 1}},
		}}}
	}

	if isErr, got := call(t, alice, "pxdesign.input.validate", design(pdbRef)); isErr || got["valid"] != true {
		t.Fatalf("owner pxdesign validate: %v", got)
	}
	if isErr, got := call(t, alice, "protenix.input.validate", predict(sdfRef)); isErr || got["valid"] != true {
		t.Fatalf("owner protenix validate: %v", got)
	}
	cases := []struct {
		token, method string
		args          map[string]interface{}
		want          string
	}{
		{bob, "pxdesign.input.validate", design(pdbRef), "input_data.target.file: " + pdbRef + ": file not found"},
		{bob, "protenix.input.validate", predict(sdfRef), "input_data[0].sequences[1].ligand.ligand: " + sdfRef + ": file not found"},
		{alice, "pxdesign.input.validate", design(sdfRef), "input_data.target.file: " + sdfRef + ": format sdf is not allowed here"},
	}
	for _, c := range cases {
		isErr, got := call(t, c.token, c.method, c.args)
		if !isErr || got["error_code"].(float64) != 10003 || !strings.HasPrefix(got["error_msg"].(string), c.want) {
			t.Errorf("%s: want %q, got %v", c.method, c.want, got)
		}
	}
}
