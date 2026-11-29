`timescale 1ns/1ps
module tb_heat_modes;
    reg clk=0; always #500 clk=~clk;
    reg reset_n=0, event_sample=0, good=1, adc_ready=1, adc_fault=0;
    reg signed [31:0] temp=35000;
    reg [31:0] target=40000;
    reg changed=0, run=0, stop=0;
    wire tx,rp,lp,re,le,enabled,relay,fault;
    wire [3:0] code;
    tec_temperature_control #(.CLK_HZ(1000000),.BAUD(100000),
        .CONTROL_MS(2),.SENSOR_TIMEOUT_MS(30),.HOST_TIMEOUT_MS(3),
        .GOOD_FRAMES_REQUIRED(1),.SLEW_PER_PWM(1000),.REVERSE_OFF_MS(1),
        .RELAY_WINDOW_MS(1000),.RELAY_MIN_PULSE_MS(50)) dut(
        clk,reset_n,event_sample,good,adc_ready,adc_fault,temp,target,
        changed,run,stop,1'b0,tx,rp,lp,re,le,enabled,relay,fault,code,event_sample,8'd1);
    integer checks=0;
    task check; input condition; input [511:0] msg;
        begin if(!condition) $fatal(1,"FAIL %0s",msg);
        checks=checks+1; $display("PASS %0s",msg); end
    endtask
    task sample; input signed [31:0] value;
        begin @(negedge clk); temp=value; event_sample=1;
        @(negedge clk); event_sample=0; repeat(5) @(negedge clk); end
    endtask
    task start;
        begin @(negedge clk); run=1; @(negedge clk); run=0;
        repeat(5) @(negedge clk); end
    endtask
    task reset;
        begin reset_n=0; repeat(3) @(negedge clk); reset_n=1; sample(35000); end
    endtask
    initial begin
        reset;
        check(!enabled && !relay && !lp,"power-on stopped");
        start;
        check(enabled && relay && lp && re && le && !rp,"5C deficit uses capped dual heat");
        check(dut.applied_command==-500 && dut.relay_duty==500,"50% output cap telemetry");
        repeat(6) begin #5000000; sample(35000); end
        check(enabled && !fault,"no PING beyond former timeout keeps heating");
        sample(39499); check(!dut.full_power,"0.501C is below full-power threshold");
        sample(39500); check(dut.heat_mode==1 && !dut.full_power,"0.500C PID");
        sample(39700); check(dut.heat_mode==1,"0.300C dual PID");
        sample(39750); check(dut.heat_mode==1,"0.250C retains dual PID");
        sample(39800); check(dut.heat_mode==2 && !relay,"0.200C relay off immediately");
        sample(39750); check(dut.heat_mode==2 && !relay,"0.250C retains bridge only");
        sample(39700); check(dut.heat_mode==1,"0.300C returns dual PID");
        sample(39900); #8000000;
        check(!relay && re && le && dut.bridge_applied<0,"fine mode H bridge heats alone");
        sample(41000); #10000000;
        check(!relay && !rp && !lp,"above target no full heat or cooling");
        sample(35000); stop=1; #1000;
        check(!relay && !lp && !re && !le,"STOP gates full power");
        stop=0; reset; start; reset_n=0; #1000;
        check(!relay && !lp && !re,"reset shuts down");
        reset; target=80000; start; sample(85000);
        check(!fault,"85C allowed boundary");
        sample(85001); check(fault && code==2 && !relay && !re,"above85C latches fault");
        reset; start; good=0; sample(35000);
        check(fault && code==4 && !relay,"bad AO sample shuts down");
        good=1; reset; start; repeat(10) begin
            adc_fault=1; #1000; adc_fault=0; #1000;
        end
        check(fault && code==3 && !relay,"ADC fault shuts down");
        adc_fault=0; reset; start; #31000000;
        check(fault && code==1 && !relay,"sensor timeout retained");
        $display("ALL HEAT MODE TESTS PASSED: %0d checks",checks); $finish;
    end
    initial begin #1000000000; $fatal(1,"timeout"); end
endmodule
