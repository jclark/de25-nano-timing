module tb_serial #(parameter int N=14);
    bit clk, valid;
    bit [N-1:0] samples;
    bit [63:0] tick;
    wire hit, ambiguous, falling;
    wire [$clog2(N)-1:0] bin;
    wire [63:0] event_tick;
    ts_serdes_decode #(.BINS(N)) dut (.*);
    task automatic drive(input bit ok, input int v, input longint unsigned t);
        samples = N'(v);
        valid = ok;
        tick = t;
        #5 clk = 1;
        #5 clk = 0;
    endtask
    initial begin
        int model, file, count, k, expected;
        file = $fopen("vectors","r");
        if (file == 0) $fatal;
        drive(1,-1,0);
        if (hit || ambiguous) $fatal(1,"first word has no predecessor");
        for (int v=0; v<(2<<N); v++) begin
            drive(0,~v, -2);
            if (hit || ambiguous) $fatal;
            drive(1,v, -1);
            if (hit || ambiguous) $fatal;
            drive(1,v>>N,0);
            count = 0;
            k = 0;
            for (int j=0; j<N; j++)
                if (v[j]!=v[j+1]) begin count++; k=j; end
            expected = count==0 ? 0 : count>1 ? 1 : 2+2*k+int'(v[k]);
            if ($fscanf(file,"%d",model)!=1 || model!=expected ||
                hit!=(count==1) || ambiguous!=(count>1) ||
                (hit && (int'(bin)!=k || falling!=v[k] || event_tick!='1)))
                $fatal(1,"window %x",v);
        end
        if ($fscanf(file,"%d",model)==1) $fatal(1,"extra vectors");
        $fclose(file);
        drive(1,0,1);
        if (!hit || !falling || bin!=0 || event_tick!=0) $fatal;
        drive(1,-1,2);
        if (!hit || falling || int'(bin)!=N-1 || event_tick!=1) $fatal;
        $display("PASS %d windows",2<<N);
        $finish;
    end
endmodule
