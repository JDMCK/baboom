package game


extra_levels := []LevelMeta {
	LevelMeta {
		template = `
           ggggg               ggg             
     sssgggsssssgggggggggggggggsssggggggggss   
   sssssssssssssssssssssssssssssssssssssssssss 
   sssss                                 sssss 
  ssss                               9   sssss 
   ss                              sss     ss  
   ss           ggss              ssss     ssss
   ss         ssss       ggss       s      ssss
  sss                     ss               ss  
  sss    ss                                ss  
   ss        gg                            ss  
  sss       ssss                           sss 
sssss                ggg                   sss 
 ssss                ss             g      ss  
  sss         ggg             g            ss  
   ss  0      sss             s            ss  
  sssggggggggggggggggggggggggggggggggggggggsss 
   sssssssssssssssssssssssssssssssssssssssssss 
      sssssssssssssssssssssssssssssssssssss 
                sss     sss                        
`,
		max_ammo = 0,
		background_index = 0,
	},
	LevelMeta {
		template = `
                        g                                                                         
                        g                                                                         
                        g                                                                         
                        g                                                                         
                        g                                               9                         
                        g   gggggggggggggggg                                                      
                        g                         rrrrrrrrrr                                      
                        g                                                                         
                        g                                         ggggggggggg     ggggggggg       
                        g                                                   g     g               
                        g                                                   g     g               
                                                                            g     g               
                              gggggg                                        g     g               
                                                                            g     g               
                                                                            g     g               
                                                                            g     g               
                      rrrrrr                                                g     g               
                                                          ggggg             g     g               
                                                                            g     g               
          ggggggg                                                                                 
                                              rrrrrrrr                                            
                       0                                                                          
sssgggggggggggggggggggggggggggggppppppppppphhhhhhhhhhhhphhhppppppppggggggggggggggggggggggggggggsss
 ssssssssssssssssssssssssssssssspppppppppppssssssssssssppppppppppppsssssssssssssssssssssssssssssss
       sssss           ssss   sssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssssss 
                               sssssss                                        sss     ss          
`,
		max_ammo = 20,
	},
}
