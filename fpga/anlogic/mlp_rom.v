// 由 gen_mlp_rom.py 生成，请勿手改（黄金模型 numpy int32）
`default_nettype none

module mlp_rom (
    input  wire [6:0]   addr,
    output reg  [127:0] data
);
  always @(*) begin
    case (addr)
      7'd0: data = 128'h5412bfa37010530b0ad1873148608eac;
      7'd1: data = 128'h243621145bd7ece77811810f6764b261;
      7'd2: data = 128'h43fd784f9fb02df651dcca4759e72c52;
      7'd3: data = 128'h00472175d608d4e8939e6b5011abe7ac;
      7'd4: data = 128'h8f28b5619bfa29e839fe075eae3404e8;
      7'd5: data = 128'hada55faa390bb50868ad320c55e63b54;
      7'd6: data = 128'h38ab071aa395cb3c848aa1900497dfb2;
      7'd7: data = 128'h4383a288c35922dd9c6b0fd9016c9c07;
      7'd8: data = 128'h21e0e64b27f0791bdcac27eb70e84a88;
      7'd9: data = 128'h8e0ad19912880efd1e0c02520f39d739;
      7'd10: data = 128'h8dc9bb4b72a18ee212630cf644fbc0e3;
      7'd11: data = 128'hee5c4456b916aa504cd293d27b686d1c;
      7'd12: data = 128'h06990543600f86631fb7b6ae31bdb4b2;
      7'd13: data = 128'ha3f481cf374e456897f5afba31a318e1;
      7'd14: data = 128'h6acbdc1b360733fdf242c8616af46999;
      7'd15: data = 128'hb44255957f4b6bef95208fffc232d762;
      7'd16: data = 128'h219eca3878fcdd195e9ef8ff1159d6dd;
      7'd17: data = 128'h95c0f2af29891ec2c77010d1b445f068;
      7'd18: data = 128'hdffaf0f673838b7d8bbe7e5aecb9703b;
      7'd19: data = 128'hfa5352397da509dcdddb1f2a5f2b123a;
      7'd20: data = 128'hd9ef659a821ac5ceddbf820f09ce723c;
      7'd21: data = 128'h9fae9f47fefd90d428abe9f4382bc416;
      7'd22: data = 128'h8a1933c450e11dd86b33f7d96b10e76d;
      7'd23: data = 128'hb40753a6f5085287b766c2d955de8de0;
      7'd24: data = 128'h924a71e962dc502b70959a1ff0e3eb69;
      7'd25: data = 128'h9292b8bf2a13a3e9715ca4a9f1aa877d;
      7'd26: data = 128'hcee2d4e6b67424539daefc4cdb24f2e7;
      7'd27: data = 128'h525c8e5996de8e1fd4af5e933b226f68;
      7'd28: data = 128'h0e26f056f46878be089171d219b80ae5;
      7'd29: data = 128'h326f6c8fbb8a946c1591a6b1ee222723;
      7'd30: data = 128'h60cd7b02904d9867b79c23e22aad4f79;
      7'd31: data = 128'hf06280e754faf55d4995e87b3dd2f133;
      7'd32: data = 128'h576632aeb3319199dbfd12319bf16939;
      7'd33: data = 128'h7bd2c1f026e6d359302631570d36581b;
      7'd34: data = 128'h4086b0f0b35c4f38a6fcc71165591bd8;
      7'd35: data = 128'h3b86ffbbc08b27535d28d43ef6bb3c9d;
      7'd36: data = 128'hb618b513d04eb3360a0abad9cf90b6c5;
      7'd37: data = 128'h887105c51238b5059a5525f9bf89253b;
      7'd38: data = 128'h98c8373957b8cb6435cc76d9db285a4d;
      7'd39: data = 128'h4e4213b87e6fb268831610132549b90b;
      7'd40: data = 128'hed620f982c51f39851d596bcaa0fb939;
      7'd41: data = 128'h0fc20a90770f7eacd4b85b75947a9650;
      7'd42: data = 128'h37b538ad5a6528fdd21bac482ff0a003;
      7'd43: data = 128'h62a72ba267698bd6b4922e7d3a7344d9;
      7'd44: data = 128'h8e8759c7fb08598d4d3be72f0e1e487f;
      7'd45: data = 128'h8853f3cb34397078b4a591f9fe843af7;
      7'd46: data = 128'h03a3d1501f6a1a7416367ab4a6560ced;
      7'd47: data = 128'hdbbbb28d9408e9d2d4f81a9ddedf2274;
      7'd48: data = 128'hd7f2ce4d35debb0e1386001796311ea5;
      7'd49: data = 128'hf69420cef608661460fce9884945d87f;
      7'd50: data = 128'he4c2e25f7f88f5d6331ced17baa3b64b;
      7'd51: data = 128'h50cbc147954fee7b06678d540df09d27;
      7'd52: data = 128'h509e650359162645e3187700461cfda3;
      7'd53: data = 128'h1ff88e6689fd4f0c324f2f4e007afe0d;
      7'd54: data = 128'hefca8ffddef9edfc81db586a0d987378;
      7'd55: data = 128'hd3940a539b385d02441e7bed0747edeb;
      7'd56: data = 128'h4de27a2102c4a1dd1b03d36cf47acbe0;
      7'd57: data = 128'h4d1c7d10dbc2745bce1b1a7af4afbd02;
      7'd58: data = 128'h7198dd47c16f306938a94b7bb194f2c2;
      7'd59: data = 128'h754af23f74116abd3469d1988f18b608;
      7'd60: data = 128'h711a09a5945216f36d7d8d613e2a1bab;
      7'd61: data = 128'h792e087de066692b47d685449a3897ca;
      7'd62: data = 128'h2040932b3382a253ede0d8e4fccb7ec0;
      7'd63: data = 128'hab76d9b6c3e0ebe1269f09684b815a41;
      7'd64: data = 128'hf20600f50bc91b26e37b9c54db88d247;
      7'd65: data = 128'hb16090fdcde794725aea68affef64579;
      7'd66: data = 128'hdcc3aac67eb8c8f42ab8d814dca93cf6;
      7'd67: data = 128'h2da668a49ad3192951021d6a9187982e;
      7'd68: data = 128'h948feff38381e7a377d01463b94e0429;
      7'd69: data = 128'he814fdfa8f32328134e785502e184a62;
      7'd70: data = 128'hb9f0241c5b6f6e5a7691f3f8765edd55;
      7'd71: data = 128'ha5900e0abdbe904846bc4d82f1a897c2;
      7'd72: data = 128'h7c150b91bd0f124234818685295ddd32;
      7'd73: data = 128'hdc79179b0258f2b453da092384365372;
      7'd74: data = 128'h0cc972f188f4f6891a49eea5003d42d7;
      7'd75: data = 128'h49eaead3ecbfa5156fece4e5f137f8ef;
      7'd76: data = 128'hffff55b100005d49ffffc8c5ffff4714;
      7'd77: data = 128'hffff867effffc9a8ffffce82ffff4afe;
      default: data = 128'd0;
    endcase
  end
endmodule
`default_nettype wire
