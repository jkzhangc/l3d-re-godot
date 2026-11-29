"""Synthetic clock/trajectory negative controls; no Godot or network required."""
import copy
import unittest
from network_motion_latency import analyze, validate_clock


def fixture():
    host=[];client=[];arrivals=[]
    for case in (0,1):
        start=1_795_938_000_000_000+case*10_000_000
        for tick in range(301):
            wall=start+tick*16667
            host.append(dict(case=case,epoch=case*1000+tick,world_x=160+tick*2,
                             wall_us=wall,us=wall-1_795_937_000_000_000,clock_span_us=2))
            if tick < 300:
                arrivals.append(dict(case=case,epoch=case*1000+tick,
                    wall_us=wall+24000,us=wall+24000-1_795_936_000_000_000,clock_span_us=2))
        for tick in range(600):
            wall=start+tick*8333
            client.append(dict(case=case,world_x=160+(tick*8333-45000)/16667*2,
                wall_us=wall,us=wall-1_795_936_000_000_000,clock_span_us=2,delay_ms=22))
    return host,client,arrivals


class MotionAgeTest(unittest.TestCase):
    def test_known_latency_and_interval(self):
        out=analyze(*fixture())
        for case in out['cases']:
            self.assertAlmostEqual(case['source_to_accepted_hot_snapshot_ms']['p50'],24)
            self.assertLess(case['source_to_gpu_state_age_lower_ms']['p50'],45)
            self.assertGreater(case['source_to_gpu_state_age_upper_ms']['p50'],45)
            self.assertLess(case['age_bracket_width_ms']['max'],21)

    def test_different_process_tick_origins_allowed(self):
        h,c,a=fixture()
        for row in c:row['us']-=900000000
        self.assertEqual(len(analyze(h,c,a)['cases']),2)

    def test_wall_clock_jump_refused(self):
        h,c,a=fixture();c[-1]['wall_us']+=10000
        with self.assertRaisesRegex(ValueError,'drift'):analyze(h,c,a)

    def test_wall_clock_reversal_refused(self):
        h,c,a=fixture();c[2]['wall_us']=c[1]['wall_us']-1
        with self.assertRaises(ValueError):analyze(h,c,a)

    def test_preempted_clock_sample_refused(self):
        h,c,a=fixture();h[100]['clock_span_us']=5000
        with self.assertRaisesRegex(ValueError,'preempted'):analyze(h,c,a)

    def test_incomplete_case_refused(self):
        h,c,a=fixture()
        with self.assertRaises(ValueError):analyze(h,[r for r in c if r['case']==0],a)

    def test_no_arrivals_refused(self):
        h,c,a=fixture()
        with self.assertRaisesRegex(ValueError,'aligned'):analyze(h,c,[])

    def test_epoch_not_converted_to_time(self):
        h,c,a=fixture()
        for row in h+a:row['epoch']+=999_999_000_000
        self.assertEqual(analyze(h,c,a)['cases'][0]['source_to_accepted_hot_snapshot_ms']['p50'],24)

    def test_missing_epoch_pair_refused(self):
        h,c,a=fixture()
        for row in a:row['epoch']+=10_000
        with self.assertRaisesRegex(ValueError,'aligned'):analyze(h,c,a)

    def test_nonmoving_source_refused(self):
        h,c,a=fixture();h[100]['world_x']=h[99]['world_x']
        with self.assertRaisesRegex(ValueError,'strictly'):analyze(h,c,a)

    def test_unmeasured_position_refused(self):
        h,c,a=fixture();c[200]['world_x']=99999
        with self.assertRaisesRegex(ValueError,'outside'):analyze(h,c,a)

    def test_arrival_before_source_refused(self):
        h,c,a=fixture()
        for row in a:row['wall_us']-=100000
        with self.assertRaisesRegex(ValueError,'precedes'):analyze(h,c,a)

    def test_clock_fields_required(self):
        rows=fixture()[0];del rows[2]['wall_us']
        with self.assertRaises(ValueError):validate_clock(rows)

    def test_nonfinite_clock_refused(self):
        rows=fixture()[0];rows[2]['wall_us']=float('nan')
        with self.assertRaises(ValueError):validate_clock(rows)

    def test_nonfinite_display_refused(self):
        h,c,a=fixture();c[200]['world_x']=float('nan')
        with self.assertRaises(ValueError):analyze(h,c,a)


if __name__=='__main__':unittest.main()
