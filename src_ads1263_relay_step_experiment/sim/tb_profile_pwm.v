`timescale 1ns/1ps
module tb_profile_pwm;
reg clk=0;always #500 clk=~clk;
reg rst=0,run=0,ev=0,changed=0;reg signed [31:0] temp;reg [31:0] target;
wire tx,rp,lp,re,le,en,relay,fault;wire[3:0]fc;
tec_temperature_control #(.CLK_HZ(1000000),.BAUD(100000),.KP_Q8(100000),.GOOD_FRAMES_REQUIRED(1),.SENSOR_TIMEOUT_MS(5000),.RELAY_WINDOW_MS(1000),.RELAY_MIN_PULSE_MS(50)) dut(
.clk(clk),.reset_n(rst),.sample_event(ev),.sample_good(1'b1),.adc_ready(1'b1),.adc_fault(1'b0),.sample_temperature_mdeg(temp),.target_mdeg(target),.target_changed(changed),.run_valid(run),.stop_valid(1'b0),.heartbeat_valid(1'b0),.pc_uart_tx(tx),.r_pwm(rp),.l_pwm(lp),.r_en(re),.l_en(le),.control_enable(en),.heater_relay(relay),.fault_latched(fault),.fault_code(fc),.adc_event(ev),.adc_error_code(8'd0));
integer n,k,rod;
task measure;input integer expected;begin
repeat(2100)@(negedge clk);n=0;repeat(1000)begin @(negedge clk);if(lp)n=n+1;end
if(n!=expected || dut.applied_command!=-expected || rp)$fatal(1,"PWM %d expected %d at target %d",n,expected,target);
end endtask
task profile;input integer t,cap;begin
rst=0;run=0;ev=0;target=t;temp=t-5000;repeat(4)@(negedge clk);rst=1;ev=1;@(negedge clk);ev=0;repeat(5)@(negedge clk);run=1;@(negedge clk);run=0;
measure(cap);
temp=t-500;ev=1;@(negedge clk);ev=0;repeat(10)@(negedge clk);
if(relay)$fatal(1,"rod not off near target");
force dut.pid_command=-16'sd900;measure(cap);
force dut.pid_command=-16'sd300;measure(300);
force dut.pid_command=16'sd100;measure(0);release dut.pid_command;
$display("PASS PWM target=%d cap=%d",t,cap);
end endtask
initial begin
profile(30000,500);profile(40000,500);profile(50000,500);profile(54999,500);
profile(55000,700);profile(60000,700);profile(64999,700);profile(65000,700);profile(70000,700);
// A target change gates old PWM immediately; re-enter low profile safely.
force dut.pid_command=-16'sd700;measure(700);
target=50000;changed=1;@(negedge clk);
if(lp || re || le || relay)$fatal(1,"target change did not gate drive");
changed=0;measure(500);release dut.pid_command;
// One full relay cycle must stay 50% even with the high target.
rst=0;target=70000;temp=65000;repeat(4)@(negedge clk);rst=1;ev=1;@(negedge clk);ev=0;repeat(5)@(negedge clk);run=1;@(negedge clk);run=0;
wait(dut.u_relay.started);wait(dut.u_relay.phase_ms==0);rod=0;
for(k=0;k<1000000;k=k+1)begin @(negedge clk);if(relay)rod=rod+1;end
if(rod!=500000)$fatal(1,"relay duty changed %d",rod);
$display("THREE PROFILE PWM TEST PASSED");$finish;end
initial begin #3000000000;$fatal(1,"timeout");end
endmodule
