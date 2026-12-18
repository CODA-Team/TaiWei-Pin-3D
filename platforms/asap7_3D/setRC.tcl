# ASAP7 3D. AES, Ibex and TPU. Final DEF geometry only.
# Model hb_nnls with rules 27f1c6d48045. R held at validated fabric values.
# Resistance in kohm/um or kohm/via. Capacitance in fF/um. HBT fixed at 3 ohm.
# M1 and M1_m have no routed samples and use LEF values.
# HBM_B and HBM_T use empirical isolated-wire priors, not signoff limits.

set_layer_rc -layer M1       -resistance 7.041750000000e-02 -capacitance 2.018000000000e-05
set_layer_rc -layer M2       -resistance 4.654337760437e-02 -capacitance 1.147972769805e-01
set_layer_rc -layer M3       -resistance 3.639719519053e-02 -capacitance 1.149056646589e-01
set_layer_rc -layer M4       -resistance 2.028975946258e-02 -capacitance 1.279321674564e-01
set_layer_rc -layer M5       -resistance 1.929429460866e-02 -capacitance 1.160279386878e-01
set_layer_rc -layer M6       -resistance 1.185902738123e-02 -capacitance 1.026055081923e-01
set_layer_rc -layer M7       -resistance 1.252971803616e-02 -capacitance 5.888870179427e-02
set_layer_rc -layer HBM_B    -resistance 1.190962477342e-02 -capacitance 6.778532608696e-02
set_layer_rc -layer HBM_T    -resistance 1.262202343755e-02 -capacitance 7.298913043478e-02
set_layer_rc -layer M6_m     -resistance 1.188881947819e-02 -capacitance 9.390854263108e-02
set_layer_rc -layer M5_m     -resistance 1.926176446423e-02 -capacitance 8.753717332149e-02
set_layer_rc -layer M4_m     -resistance 2.029158080009e-02 -capacitance 1.112258043490e-01
set_layer_rc -layer M3_m     -resistance 3.636874972642e-02 -capacitance 1.124789340451e-01
set_layer_rc -layer M2_m     -resistance 4.647838724478e-02 -capacitance 1.293507721016e-01
set_layer_rc -layer M1_m     -resistance 7.041750000000e-02 -capacitance 2.018000000000e-05
set_layer_rc -via V1       -resistance 1.749405931387e-02
set_layer_rc -via V2       -resistance 1.768632332836e-02
set_layer_rc -via V3       -resistance 1.784214198310e-02
set_layer_rc -via V4       -resistance 1.223310793694e-02
set_layer_rc -via V5       -resistance 1.213796468885e-02
set_layer_rc -via V6       -resistance 8.502995951774e-03
set_layer_rc -via V_HB_B   -resistance 8.858989179619e-03
set_layer_rc -via hb_layer -resistance 3.000000000000e-03
set_layer_rc -via V_HB_T   -resistance 8.724902929590e-03
set_layer_rc -via V5_m     -resistance 1.195105917279e-02
set_layer_rc -via V4_m     -resistance 1.239036233129e-02
set_layer_rc -via V3_m     -resistance 1.774319791720e-02
set_layer_rc -via V2_m     -resistance 1.776390040113e-02
set_layer_rc -via V1_m     -resistance 1.745156011630e-02
set_wire_rc -signal -resistance 3.515950127375e-02 -capacitance 1.157949555337e-01
set_wire_rc -clock -resistance 3.022536581235e-02 -capacitance 1.109617491109e-01
