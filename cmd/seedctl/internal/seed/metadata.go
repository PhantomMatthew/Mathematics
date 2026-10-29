package seed

import course "github.com/phantommatthew/mathematics/pkg/curriculum"

func (c Curriculum) metadata() course.Metadata {
	return (course.Metadata{
		Version: c.Version, GradeMin: c.GradeMin, GradeMax: c.GradeMax,
		CourseScope: c.CourseScope, ReviewStatus: c.ReviewStatus, BasedOn: c.BasedOn,
		ReviewedBy: c.ReviewedBy, ReviewedAt: c.ReviewedAt,
	}).WithDefaults(c.Stage)
}
