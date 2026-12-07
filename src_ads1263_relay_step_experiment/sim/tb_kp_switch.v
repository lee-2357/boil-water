`timescale 1ns/1ps
module tb_kp_switch;
reg clk=0; always #5 clk=~clk;
reg rst=0,tick=0;reg [31:0] target;reg signed [31:0] temp;
wire signed [15:0] cmd;
tec_pid_fixed #(.KP_Q8(100000),.KP_HIGH_Q8(400000),.KI_Q8(13),.KD_Q8(0),.LIMIT_PERMILLE(1000)) dut(
.clk(clk),.reset_n(rst),.enable(1'b1),.tick(tick),.temperature_mdeg(temp),.target_mdeg(target),.command_permille(cmd));
task step;begin @(negedge clk);tick=1;@(negedge clk);tick=0;repeat(100)@(negedge clk);end endtask
reg signed [63:0] saved;
task profile;input integer t,p,i,cap;begin
rst=0;target=t;temp=t-10;repeat(3)@(negedge clk);rst=1;step;
if(dut.p_term!=-10*p || dut.i_step!=-10*i || dut.active_limit_permille!=cap)$fatal(1,"profile mismatch at %d",t);
saved=dut.integral_q8;temp=t+10;step;
if(t>=65000 ? dut.integral_q8<=saved : dut.integral_q8!==saved)$fatal(1,"I recovery mismatch at %d",t);
$display("PASS target=%d P=%d I=%d internal cap=%d",t,p,i,cap);
end endtask
initial begin
profile(30000,100000,13,1000);profile(40000,100000,13,1000);profile(50000,100000,13,1000);
profile(51000,100000,13,1000);profile(54999,100000,13,1000);
profile(55000,400000,13,700);profile(60000,400000,13,700);profile(64999,400000,13,700);
profile(65000,100000,512,700);profile(70000,100000,512,700);
// Physical ceiling anti-windup and no positive integral in the high profile.
rst=0;target=70000;temp=68000;repeat(3)@(negedge clk);rst=1;step;
saved=dut.integral_q8;step;
if(cmd!=-700 || dut.integral_q8!==saved)$fatal(1,"high profile saturation windup");
rst=0;temp=70050;repeat(3)@(negedge clk);rst=1;step;
if(dut.integral_q8!=0 || cmd<0)$fatal(1,"positive integral above target");
$display("THREE PROFILE PID TEST PASSED");$finish;end
initial begin #1000000;$fatal(1,"timeout");end
endmodule
