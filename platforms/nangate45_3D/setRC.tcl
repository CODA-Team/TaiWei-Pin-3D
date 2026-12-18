# Nangate45 3D. Matched RCX rules a120c3afaad4.
# AES / Ibex / TPU training nets only. DEF lengths and counts, OpenRCX SPEF.
# Wires use fF/um and kohm/um. Vias use kohm. hb_layer fixed to LEF 3 ohm.
# Signal and clock averages use training length by category.
# Retained reference R values for unobserved layers: M1, M1_m
# Retained platform C values for unsupported or zero NNLS layers: M1, M8_m, M7_m, M1_m

set_layer_rc -layer M1         -resistance 5.428600000000e-03 -capacitance 1.960000000000e-01
set_layer_rc -layer M2         -resistance 3.651612655291e-03 -capacitance 1.318415174035e-01
set_layer_rc -layer M3         -resistance 3.587697895389e-03 -capacitance 1.516974082498e-01
set_layer_rc -layer M4         -resistance 1.506898001713e-03 -capacitance 1.769969935142e-01
set_layer_rc -layer M5         -resistance 1.508974724149e-03 -capacitance 1.461564156832e-01
set_layer_rc -layer M6         -resistance 1.499176683605e-03 -capacitance 1.665189902904e-01
set_layer_rc -layer M7         -resistance 1.894269220766e-04 -capacitance 1.451400749201e-01
set_layer_rc -layer M8         -resistance 1.898693534767e-04 -capacitance 1.758947890839e-01
set_layer_rc -layer M9         -resistance 3.683435750686e-05 -capacitance 2.673682603000e-01
set_layer_rc -layer M10        -resistance 3.789837052739e-05 -capacitance 2.678505597508e-01
set_layer_rc -layer M9_m       -resistance 3.597625251334e-05 -capacitance 1.984061624891e-01
set_layer_rc -layer M8_m       -resistance 2.436895494094e-04 -capacitance 1.870000000000e-01
set_layer_rc -layer M7_m       -resistance 2.323695118323e-04 -capacitance 2.052000000000e-01
set_layer_rc -layer M6_m       -resistance 1.514496123391e-03 -capacitance 1.483828670036e-01
set_layer_rc -layer M5_m       -resistance 1.509724095082e-03 -capacitance 1.263788097956e-01
set_layer_rc -layer M4_m       -resistance 1.499760136199e-03 -capacitance 1.785745190874e-01
set_layer_rc -layer M3_m       -resistance 3.579886933978e-03 -capacitance 1.435431204983e-01
set_layer_rc -layer M2_m       -resistance 3.659244421500e-03 -capacitance 1.511238567740e-01
set_layer_rc -layer M1_m       -resistance 5.428600000000e-03 -capacitance 1.960000000000e-01
set_layer_rc -via via1       -resistance 5.186275364697e-03
set_layer_rc -via via2       -resistance 5.068980994088e-03
set_layer_rc -via via3       -resistance 5.287550524004e-03
set_layer_rc -via via4       -resistance 2.998412457765e-03
set_layer_rc -via via5       -resistance 3.154766418216e-03
set_layer_rc -via via6       -resistance 2.983050211331e-03
set_layer_rc -via via7       -resistance 1.036769641015e-03
set_layer_rc -via via8       -resistance 1.033842909508e-03
set_layer_rc -via via9       -resistance 5.386759214322e-04
set_layer_rc -via hb_layer   -resistance 3.000000000000e-03
set_layer_rc -via via8_m     -resistance 8.962666297114e-04
set_layer_rc -via via7_m     -resistance 9.773017366771e-04
set_layer_rc -via via6_m     -resistance 3.155160756216e-03
set_layer_rc -via via5_m     -resistance 3.066150678979e-03
set_layer_rc -via via4_m     -resistance 3.128028508631e-03
set_layer_rc -via via3_m     -resistance 5.282012419874e-03
set_layer_rc -via via2_m     -resistance 5.041680842991e-03
set_layer_rc -via via1_m     -resistance 5.182604479450e-03
set_wire_rc -signal -resistance 3.179523332487e-03 -capacitance 1.517106735942e-01
set_wire_rc -clock -resistance 2.810470405477e-03 -capacitance 1.542872733740e-01
