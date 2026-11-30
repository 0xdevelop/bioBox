package bb_ability_flow

import "testing"

func TestTopStructurePrefersRankedDesign(t *testing.T) {
	list := func(paths ...string) []interface{} {
		out := []interface{}{}
		for _, p := range paths {
			out = append(out, map[string]interface{}{"path": p})
		}
		return out
	}
	cases := map[string][]interface{}{
		"output/design_outputs/x/passing-AF2-IG-easy/rank_1.cif": list("output/global_run_0/x/seed_1/predictions/x_sample_0.cif", "output/design_outputs/x/orig_designed/rank_1.cif", "output/design_outputs/x/passing-AF2-IG-easy/rank_1.cif"),
		"output/design_outputs/x/orig_designed/rank_1.cif":       list("output/design_outputs/x/orig_designed/rank_2.cif", "output/design_outputs/x/orig_designed/rank_1.cif"),
		"output/deca/seed_101/predictions/deca_sample_0.cif":     list("run.log", "output/deca/seed_101/predictions/deca_summary_confidence_sample_0.json", "output/deca/seed_101/predictions/deca_sample_0.cif"),
		"": list("run.log"),
	}
	for want, artifacts := range cases {
		if got := topStructure(artifacts); got != want {
			t.Errorf("want %q got %q", want, got)
		}
	}
}
