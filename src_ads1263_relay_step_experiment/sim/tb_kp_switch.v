`timescale 1ns/1ps
module tb_kp_switch;
    reg clk=0;
    always #500 clk=~clk;
    reg reset_n=0, tick=0;
    wire signed [15:0] command_low, command_high;
    tec_pid_fixed #(.KP_Q8(100000),.KP_HIGH_Q8(400000),
        .KI_Q8(13),.KD_Q8(0),.LIMIT_PERMILLE(1000)) low_target (
        .clk(clk),.reset_n(reset_n),.enable(1'b1),.tick(tick),
        .temperature_mdeg(32'sd40000),.target_mdeg(32'd50999),
        .command_permille(command_low));
    tec_pid_fixed #(.KP_Q8(100000),.KP_HIGH_Q8(400000),
        .KI_Q8(13),.KD_Q8(0),.LIMIT_PERMILLE(1000)) high_target (
        .clk(clk),.reset_n(reset_n),.enable(1'b1),.tick(tick),
        .temperature_mdeg(32'sd40000),.target_mdeg(32'd51000),
        .command_permille(command_high));

    initial begin
        repeat(3) @(negedge clk);
        reset_n=1;
        @(negedge clk); tick=1;
        @(negedge clk); tick=0;
        repeat(2) @(negedge clk);
        if (low_target.p_term !== -64'sd1099900000)
            $fatal(1,"KP below 51 C was not 100000: %0d",low_target.p_term);
        if (high_target.p_term !== -64'sd4400000000)
            $fatal(1,"KP at 51 C was not 400000: %0d",high_target.p_term);
        $display("KP SWITCH TEST PASSED");
        $finish;
    end
    initial begin #1000000; $fatal(1,"timeout"); end
endmodule
