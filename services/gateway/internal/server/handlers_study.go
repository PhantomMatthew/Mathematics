package server

func (s *Server) registerStudyRoutes() {
	s.mux.HandleFunc("GET /study/plans", s.notebookEndpoint("study.plan.list"))
	s.mux.HandleFunc("POST /study/plans", s.notebookEndpoint("study.plan.create"))
	s.mux.HandleFunc("GET /study/plans/{id}", s.notebookEndpoint("study.plan.get"))
	s.mux.HandleFunc("DELETE /study/plans/{id}", s.notebookEndpoint("study.plan.delete"))
	s.mux.HandleFunc("POST /study/plans/{id}/tasks/{task_id}/complete", s.notebookEndpoint("study.plan.complete"))
	s.mux.HandleFunc("GET /study/report", s.notebookEndpoint("study.report"))
	s.mux.HandleFunc("GET /mistakes/{id}/hints", s.notebookEndpoint("study.hints"))
}
